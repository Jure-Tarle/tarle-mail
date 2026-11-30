import { and, desc, eq, inArray, isNotNull, isNull, lt, or, sql } from "drizzle-orm";
import { NextResponse } from "next/server";
import type { AppDatabase } from "@/db";
import { escapeLike } from "@/db/sql";
import { driveItems, driveShares, driveUploadParts, messageAttachments, messages, users } from "@/db/schema";
import { isMailboxInKeyScope, messageOutsideKeyScope } from "@/lib/api/native-mailbox-scope";
import { getAttachmentForUser } from "@/lib/email/attachments";
import { newId } from "@/lib/ids";
import { getMailboxAccessLevel, hasMailboxPermission } from "@/lib/mailboxes/access";
import { deleteDriveItems, getDriveChain, getDriveItem, getDriveRole, toDriveItemDtos, withoutTrashedAncestors } from "./access";
import { listDriveAttachments } from "./attachments";
import { driveTypesCondition, parseDriveCategories } from "./categories";
import { streamDriveFile } from "./content";
import { deleteUnreferencedObjects } from "./shared-objects";
import { getDriveStorageLimit, getDriveStorageUsed } from "./storage";
import type { DriveRole, DriveRow } from "./types";
import { canEditDrive, DRIVE_MAX_FILE_BYTES, DRIVE_MAX_PARTS, DRIVE_PART_BYTES, DRIVE_UPLOAD_RESUME_MS, driveObjectKey, normalizeDriveName, toDriveCrumbs } from "./utils";

/**
 * The Drive handlers behind both the web session routes (`/api/drive/*`) and the native app routes
 * (`/api/v1/drive/*`). The routes authenticate (and apply the Drive gate) and pass the context in;
 * everything after that is shared, so the two cannot drift apart. `mailboxIds` is a native key's
 * mailbox restriction (null or absent: none); it only narrows the email attachments a key can reach.
 */
export type DriveContext = {
	env: CloudflareEnv;
	db: AppDatabase;
	user: typeof users.$inferSelect;
	mailboxIds?: string[] | null;
};

const MAX_BULK_ITEMS = 200;
const MAX_BULK_ATTACHMENTS = 200;

const readJson = (request: Request) => request.json().catch(() => ({}));

export async function listItems({ env, db, user, mailboxIds = null }: DriveContext, request: Request) {
	const url = new URL(request.url);
	const view = url.searchParams.get("view") ?? "my";
	const parentId = url.searchParams.get("parent");
	const query = url.searchParams.get("q")?.trim();
	const types = parseDriveCategories(url.searchParams.get("types"));
	// With a type filter, files must match but folders stay listed so you can still browse into them.
	const typeFilter = types.length ? or(eq(driveItems.kind, "folder"), driveTypesCondition(types))! : undefined;

	const meta = { storageUsed: await getDriveStorageUsed(db, user.id), storageLimit: await getDriveStorageLimit(env) };
	const respond = (items: Awaited<ReturnType<typeof toDriveItemDtos>>, extra: { path?: ReturnType<typeof toDriveCrumbs>; role: DriveRole }) => NextResponse.json({ items, path: extra.path ?? [], role: extra.role, ...meta });

	if (parentId) {
		const folder = await getDriveItem(db, parentId);
		const role = folder?.kind === "folder" ? await getDriveRole(db, user.id, folder) : null;
		if (!folder || !role) return NextResponse.json({ error: "Folder not found" }, { status: 404 });
		const rows = await db.select().from(driveItems).where(and(eq(driveItems.parentId, folder.id), isNull(driveItems.trashedAt), isNull(driveItems.uploadId), typeFilter));
		const chain = await getDriveChain(db, folder);
		// For shared folders the breadcrumb starts at the folder the user was given access to.
		const visibleChain = role === "owner" ? chain : await trimToSharedRoot(db, user.id, chain);
		return respond(await toDriveItemDtos(db, rows, user.id, () => role), { path: toDriveCrumbs(visibleChain), role });
	}

	if (view === "attachments") return respond(await listDriveAttachments(db, user, types, false, mailboxIds), { role: "view" });

	if (view === "shared") {
		const rows = await db
			.select({ item: driveItems, role: driveShares.role })
			.from(driveShares)
			.innerJoin(driveItems, eq(driveShares.itemId, driveItems.id))
			.where(and(eq(driveShares.userId, user.id), isNull(driveItems.trashedAt), isNull(driveItems.uploadId), typeFilter))
			.orderBy(desc(driveShares.createdAt));
		const roles = new Map(rows.map((row) => [row.item.id, row.role as DriveRole]));
		return respond(await toDriveItemDtos(db, rows.map((row) => row.item), user.id, (row) => roles.get(row.id) ?? "view"), { role: "view" });
	}

	if (view === "trash") {
		const rows = await db.select().from(driveItems).where(and(eq(driveItems.ownerId, user.id), isNotNull(driveItems.trashedAt), typeFilter)).orderBy(desc(driveItems.trashedAt));
		const trashedAttachments = await listDriveAttachments(db, user, types, true, mailboxIds);
		const merged = [...await toDriveItemDtos(db, rows, user.id), ...trashedAttachments].sort((a, b) => (b.trashedAt ?? "").localeCompare(a.trashedAt ?? ""));
		return respond(merged, { role: "owner" });
	}

	// My Drive. A type filter, like a search, looks through every folder instead of only the top level.
	if (types.length && !query) {
		const rows = await db.select().from(driveItems).where(and(eq(driveItems.ownerId, user.id), eq(driveItems.kind, "file"), isNull(driveItems.trashedAt), isNull(driveItems.uploadId), driveTypesCondition(types))).orderBy(desc(driveItems.updatedAt)).limit(1000);
		return respond(await toDriveItemDtos(db, await withoutTrashedAncestors(db, rows), user.id), { role: "owner" });
	}
	const conditions = [eq(driveItems.ownerId, user.id), isNull(driveItems.trashedAt), isNull(driveItems.uploadId)];
	if (query) conditions.push(sql`${driveItems.name} like ${`%${escapeLike(query)}%`} escape '!'`);
	else conditions.push(isNull(driveItems.parentId));
	if (typeFilter) conditions.push(typeFilter);
	const rows = await db.select().from(driveItems).where(and(...conditions)).orderBy(desc(driveItems.updatedAt)).limit(query ? 200 : 1000);
	return respond(await toDriveItemDtos(db, rows, user.id), { role: "owner" });
}

async function trimToSharedRoot(db: AppDatabase, userId: string, chain: Awaited<ReturnType<typeof getDriveChain>>) {
	for (let index = 0; index < chain.length; index += 1) {
		const [share] = await db.select({ id: driveShares.id }).from(driveShares).where(and(eq(driveShares.itemId, chain[index].id), eq(driveShares.userId, userId))).limit(1);
		if (share) return chain.slice(index);
	}
	return chain;
}

/** Creates a folder. */
export async function createFolder({ db, user }: DriveContext, request: Request) {
	const body = await readJson(request) as { name?: unknown; parentId?: unknown };
	const name = normalizeDriveName(body.name);
	if (!name) return NextResponse.json({ error: "Enter a folder name" }, { status: 400 });
	let ownerId = user.id;
	let parentId: string | null = null;
	if (typeof body.parentId === "string" && body.parentId) {
		const parent = await getDriveItem(db, body.parentId);
		const role = parent?.kind === "folder" ? await getDriveRole(db, user.id, parent) : null;
		if (!parent || !canEditDrive(role)) return NextResponse.json({ error: "Folder not found" }, { status: 404 });
		parentId = parent.id;
		ownerId = parent.ownerId;
	}
	const now = new Date();
	const row = { id: newId("drv"), ownerId, parentId, kind: "folder" as const, name, r2Key: null, size: 0, contentType: "application/x-directory", uploadId: null, uploadPartSize: null, uploadFingerprint: null, linkToken: null, trashedAt: null, createdAt: now, updatedAt: now };
	await db.insert(driveItems).values(row);
	const [item] = await toDriveItemDtos(db, [row], user.id, () => (ownerId === user.id ? "owner" : "edit"));
	return NextResponse.json({ item });
}

/** Every folder the user owns (not trashed), flat; the client builds the tree for the "Move to folder" menu. */
export async function listFolders({ db, user }: DriveContext) {
	const rows = await db.select().from(driveItems).where(and(eq(driveItems.ownerId, user.id), eq(driveItems.kind, "folder"), isNull(driveItems.trashedAt))).limit(2000);
	const folders = await withoutTrashedAncestors(db, rows);
	return NextResponse.json({ folders: folders.map((folder) => ({ id: folder.id, name: folder.name, parentId: folder.parentId })) });
}

/** Rename, move to trash or restore. */
export async function updateItem({ db, user }: DriveContext, id: string, request: Request) {
	const item = await getDriveItem(db, id);
	if (!item) return NextResponse.json({ error: "Not found" }, { status: 404 });
	const body = await readJson(request) as { name?: unknown; trashed?: unknown };
	// An empty or unreadable body would change nothing and still answer 200; it is a broken request.
	if (body.name === undefined && typeof body.trashed !== "boolean") return NextResponse.json({ error: "Invalid request" }, { status: 400 });
	const restoring = body.trashed === false && !!item.trashedAt;
	const role = await getDriveRole(db, user.id, item, restoring);
	if (!canEditDrive(role)) return NextResponse.json({ error: "Not found" }, { status: 404 });
	// Editors may move an item to the trash; only the owner can bring it back.
	if (body.trashed === false && role !== "owner") return NextResponse.json({ error: "Only the owner can do that" }, { status: 403 });
	const patch: Partial<typeof driveItems.$inferInsert> = { updatedAt: new Date() };
	if (body.name !== undefined) {
		const name = normalizeDriveName(body.name);
		if (!name) return NextResponse.json({ error: "Enter a name" }, { status: 400 });
		patch.name = name;
	}
	if (typeof body.trashed === "boolean") patch.trashedAt = body.trashed ? new Date() : null;
	await db.update(driveItems).set(patch).where(eq(driveItems.id, id));
	const [updated] = await toDriveItemDtos(db, [{ ...item, ...patch } as typeof item], user.id, () => role!);
	return NextResponse.json({ item: updated });
}

/** Permanently deletes an item the owner has already moved to the trash. */
export async function deleteItem({ env, db, user }: DriveContext, id: string) {
	const item = await getDriveItem(db, id);
	if (!item || item.ownerId !== user.id) return NextResponse.json({ error: "Not found" }, { status: 404 });
	if (!item.trashedAt) return NextResponse.json({ error: "Move the item to trash first" }, { status: 409 });
	await deleteDriveItems(env, [item]);
	return NextResponse.json({ ok: true });
}

/**
 * Applies one action to several items: trash, restore, move or delete (forever, trashed items only). Anyone who can edit
 * an item may move it to the trash; restoring, moving and deleting forever are for the owner. Moving a trashed item
 * also takes it out of the trash, so it can be dragged from Trash straight into a folder.
 */
export async function bulkItems({ env, db, user }: DriveContext, request: Request) {
	const body = await readJson(request) as { action?: unknown; ids?: unknown; parentId?: unknown };
	const ids = Array.isArray(body.ids) ? [...new Set(body.ids.filter((id): id is string => typeof id === "string"))] : [];
	if (!ids.length || ids.length > MAX_BULK_ITEMS) return NextResponse.json({ error: "Select between 1 and 200 items" }, { status: 400 });

	const owned: DriveRow[] = [];
	for (let index = 0; index < ids.length; index += 50) {
		owned.push(...await db.select().from(driveItems).where(inArray(driveItems.id, ids.slice(index, index + 50))));
	}
	if (owned.length !== ids.length) return NextResponse.json({ error: "Not found" }, { status: 404 });
	for (const row of owned) {
		const allowed = row.ownerId === user.id || (body.action === "trash" && canEditDrive(await getDriveRole(db, user.id, row)));
		if (!allowed) return NextResponse.json({ error: "Only the owner can change these items" }, { status: 403 });
	}
	const update = async (rows: DriveRow[], set: Partial<typeof driveItems.$inferInsert>) => {
		const targets = rows.map((row) => row.id);
		for (let index = 0; index < targets.length; index += 50) await db.update(driveItems).set({ ...set, updatedAt: new Date() }).where(inArray(driveItems.id, targets.slice(index, index + 50)));
		return targets.length;
	};

	if (body.action === "trash") return NextResponse.json({ count: await update(owned.filter((row) => !row.trashedAt), { trashedAt: new Date() }) });
	if (body.action === "restore") return NextResponse.json({ count: await update(owned.filter((row) => row.trashedAt), { trashedAt: null }) });
	if (body.action === "delete") {
		const trashed = owned.filter((row) => row.trashedAt);
		if (trashed.length) await deleteDriveItems(env, trashed);
		return NextResponse.json({ count: trashed.length });
	}
	if (body.action === "move") {
		let parentId: string | null = null;
		if (typeof body.parentId === "string" && body.parentId) {
			const destination = await getDriveItem(db, body.parentId);
			if (!destination || destination.ownerId !== user.id || destination.kind !== "folder" || destination.trashedAt || destination.uploadId) return NextResponse.json({ error: "Folder not found" }, { status: 404 });
			// A folder cannot move into itself or anything beneath it.
			const chain = new Set((await getDriveChain(db, destination)).map((row) => row.id));
			if (owned.some((row) => chain.has(row.id))) return NextResponse.json({ error: "Cannot move a folder into itself" }, { status: 400 });
			parentId = destination.id;
		}
		return NextResponse.json({ count: await update(owned.filter((row) => row.parentId !== parentId || row.trashedAt), { parentId, trashedAt: null }) });
	}
	return NextResponse.json({ error: "Unknown action" }, { status: 400 });
}

/**
 * Starts an upload. The file itself is then sent as raw (non multipart/form-data) PUT requests, because the runtime
 * treats every multipart POST as a server action and rejects bodies over 1 MB.
 */
export async function startUpload({ env, db, user }: DriveContext, request: Request) {
	const body = await readJson(request) as { name?: unknown; size?: unknown; contentType?: unknown; parentId?: unknown; fingerprint?: unknown };
	const size = typeof body.size === "number" && Number.isInteger(body.size) && body.size >= 0 ? body.size : null;
	const name = normalizeDriveName(body.name) ?? "Untitled";
	if (size === null) return NextResponse.json({ error: "Invalid file size" }, { status: 400 });
	if (size > DRIVE_MAX_FILE_BYTES) return NextResponse.json({ error: "File is too large" }, { status: 413 });

	let ownerId = user.id;
	let parentId: string | null = null;
	if (typeof body.parentId === "string" && body.parentId) {
		const parent = await getDriveItem(db, body.parentId);
		const role = parent?.kind === "folder" ? await getDriveRole(db, user.id, parent) : null;
		if (!parent || !canEditDrive(role)) return NextResponse.json({ error: "Folder not found" }, { status: 404 });
		parentId = parent.id;
		ownerId = parent.ownerId;
	}

	const fingerprint = typeof body.fingerprint === "string" ? body.fingerprint.slice(0, 100) : "";

	// Uploads nobody came back to are discarded so they do not pile up.
	const stale = await db.select().from(driveItems).where(and(eq(driveItems.ownerId, ownerId), isNotNull(driveItems.uploadId), lt(driveItems.updatedAt, new Date(Date.now() - DRIVE_UPLOAD_RESUME_MS)))).limit(20);
	for (const old of stale) {
		await env.BUCKET.resumeMultipartUpload(old.r2Key ?? driveObjectKey(old.ownerId, old.id), old.uploadId!).abort().catch(() => undefined);
		await db.delete(driveUploadParts).where(eq(driveUploadParts.itemId, old.id));
		await db.delete(driveItems).where(eq(driveItems.id, old.id));
	}

	// The same file picked again continues the upload that was interrupted.
	if (fingerprint && size > 0) {
		const [pending] = await db.select().from(driveItems).where(and(eq(driveItems.ownerId, ownerId), parentId ? eq(driveItems.parentId, parentId) : isNull(driveItems.parentId), eq(driveItems.name, name), eq(driveItems.size, size), eq(driveItems.uploadFingerprint, fingerprint), isNotNull(driveItems.uploadId))).limit(1);
		if (pending?.uploadPartSize) {
			const done = await db.select({ partNumber: driveUploadParts.partNumber }).from(driveUploadParts).where(eq(driveUploadParts.itemId, pending.id));
			await db.update(driveItems).set({ updatedAt: new Date() }).where(eq(driveItems.id, pending.id));
			return NextResponse.json({ id: pending.id, partSize: pending.uploadPartSize, parts: Math.ceil(size / pending.uploadPartSize), uploaded: done.map((part) => part.partNumber), resumed: true });
		}
	}

	const limit = await getDriveStorageLimit(env);
	if (limit !== null && (await getDriveStorageUsed(db, ownerId)) + size > limit) return NextResponse.json({ error: "Not enough Drive storage left for this file" }, { status: 413 });

	const id = newId("drv");
	const key = driveObjectKey(ownerId, id);
	const contentType = typeof body.contentType === "string" && body.contentType ? body.contentType.slice(0, 255) : "application/octet-stream";
	const now = new Date();
	const row: typeof driveItems.$inferSelect = { id, ownerId, parentId, kind: "file", name, r2Key: key, size, contentType, uploadId: null, uploadPartSize: null, uploadFingerprint: null, linkToken: null, trashedAt: null, createdAt: now, updatedAt: now };
	const role = ownerId === user.id ? "owner" : "edit";

	// Multipart uploads need at least one part, so an empty file is simply stored.
	if (size === 0) {
		await env.BUCKET.put(key, new Uint8Array(0), { httpMetadata: { contentType } });
		try { await db.insert(driveItems).values(row); }
		catch (error) { await env.BUCKET.delete(key); throw error; }
		const [item] = await toDriveItemDtos(db, [row], user.id, () => role);
		return NextResponse.json({ item, complete: true });
	}

	const upload = await env.BUCKET.createMultipartUpload(key, { httpMetadata: { contentType } });
	row.uploadId = upload.uploadId;
	row.uploadPartSize = DRIVE_PART_BYTES;
	row.uploadFingerprint = fingerprint || null;
	try { await db.insert(driveItems).values(row); }
	catch (error) { await upload.abort(); throw error; }
	return NextResponse.json({ id, partSize: DRIVE_PART_BYTES, parts: Math.ceil(size / DRIVE_PART_BYTES), uploaded: [] });
}

async function loadPending({ env, db, user }: DriveContext, id: string) {
	const item = await getDriveItem(db, id);
	const role = item ? await getDriveRole(db, user.id, item) : null;
	if (!item || !item.uploadId || !canEditDrive(role)) return { error: NextResponse.json({ error: "Upload not found" }, { status: 404 }) } as const;
	const upload = env.BUCKET.resumeMultipartUpload(item.r2Key ?? driveObjectKey(item.ownerId, item.id), item.uploadId);
	return { item, upload, role: role! } as const;
}

/** Uploads one part. The body is the raw bytes of the part. */
export async function uploadPart(context: DriveContext, id: string, request: Request) {
	const pending = await loadPending(context, id);
	if (pending.error) return pending.error;
	const partNumber = Number(new URL(request.url).searchParams.get("part"));
	const length = Number(request.headers.get("content-length"));
	const partSize = pending.item.uploadPartSize ?? 0;
	const total = partSize ? Math.ceil(pending.item.size / partSize) : 0;
	if (!Number.isInteger(partNumber) || partNumber < 1 || partNumber > Math.min(total, DRIVE_MAX_PARTS)) return NextResponse.json({ error: "Invalid part number" }, { status: 400 });
	// R2 needs every part but the last to be the same size, and the size the client declared must add up.
	const expected = partNumber < total ? partSize : pending.item.size - (total - 1) * partSize;
	if (!request.body || length !== expected) return NextResponse.json({ error: "Invalid part size" }, { status: 400 });
	const part = await pending.upload.uploadPart(partNumber, request.body);
	await context.db.insert(driveUploadParts).values({ itemId: pending.item.id, partNumber, etag: part.etag }).onConflictDoUpdate({ target: [driveUploadParts.itemId, driveUploadParts.partNumber], set: { etag: part.etag } });
	await context.db.update(driveItems).set({ updatedAt: new Date() }).where(eq(driveItems.id, pending.item.id));
	return NextResponse.json({ partNumber, etag: part.etag });
}

/** Finishes the upload from the recorded parts and makes the file visible. */
export async function completeUpload(context: DriveContext, id: string) {
	const pending = await loadPending(context, id);
	if (pending.error) return pending.error;
	const { db, user } = context;
	const parts = await db.select({ partNumber: driveUploadParts.partNumber, etag: driveUploadParts.etag }).from(driveUploadParts).where(eq(driveUploadParts.itemId, pending.item.id));
	const total = pending.item.uploadPartSize ? Math.ceil(pending.item.size / pending.item.uploadPartSize) : 0;
	if (!total || parts.length !== total) return NextResponse.json({ error: "Some parts are missing" }, { status: 409 });
	let object;
	try { object = await pending.upload.complete(parts); }
	catch { return NextResponse.json({ error: "Could not complete the upload" }, { status: 400 }); }
	const row = { ...pending.item, size: object.size, uploadId: null, uploadPartSize: null, uploadFingerprint: null, updatedAt: new Date() };
	await db.update(driveItems).set({ size: row.size, uploadId: null, uploadPartSize: null, uploadFingerprint: null, updatedAt: row.updatedAt }).where(eq(driveItems.id, pending.item.id));
	await db.delete(driveUploadParts).where(eq(driveUploadParts.itemId, pending.item.id));
	const [item] = await toDriveItemDtos(db, [row], user.id, () => pending.role);
	return NextResponse.json({ item });
}

/** Abandons an upload and discards what was sent. */
export async function abortUpload(context: DriveContext, id: string) {
	const pending = await loadPending(context, id);
	if (pending.error) return pending.error;
	await pending.upload.abort().catch(() => undefined);
	await context.db.delete(driveUploadParts).where(eq(driveUploadParts.itemId, pending.item.id));
	await context.db.delete(driveItems).where(eq(driveItems.id, pending.item.id));
	return NextResponse.json({ ok: true });
}

export async function getItemContent({ env, db, user }: DriveContext, id: string, request: Request) {
	const item = await getDriveItem(db, id);
	if (!item || !(await getDriveRole(db, user.id, item))) return new Response("Not found", { status: 404 });
	return streamDriveFile(env, request, item, new URL(request.url).searchParams.get("download") === "1");
}

/** The item, or a 404 unless the user owns it and it is not in the trash. Only owners manage shares and the link. */
async function loadOwnedItem({ db, user }: DriveContext, id: string) {
	const item = await getDriveItem(db, id);
	if (!item || item.ownerId !== user.id || item.trashedAt) return { error: NextResponse.json({ error: "Not found" }, { status: 404 }) } as const;
	return { item } as const;
}

async function listShares(db: AppDatabase, itemId: string) {
	return db
		.select({ id: driveShares.id, userId: driveShares.userId, name: users.name, email: users.email, role: driveShares.role })
		.from(driveShares)
		.innerJoin(users, eq(driveShares.userId, users.id))
		.where(eq(driveShares.itemId, itemId))
		.orderBy(driveShares.createdAt);
}

export async function getShares(context: DriveContext, id: string) {
	const owned = await loadOwnedItem(context, id);
	if (owned.error) return owned.error;
	return NextResponse.json({ shares: await listShares(context.db, owned.item.id), linkToken: owned.item.linkToken });
}

export async function addShare(context: DriveContext, id: string, request: Request) {
	const owned = await loadOwnedItem(context, id);
	if (owned.error) return owned.error;
	const { db, user } = context;
	const { item } = owned;
	const body = await readJson(request) as { email?: unknown; role?: unknown };
	const email = typeof body.email === "string" ? body.email.trim().toLowerCase() : "";
	const role = body.role === "edit" ? "edit" : "view";
	if (!email) return NextResponse.json({ error: "Enter an email address" }, { status: 400 });
	const [target] = await db.select({ id: users.id }).from(users).where(eq(users.email, email)).limit(1);
	if (!target) return NextResponse.json({ error: "No account uses that email address" }, { status: 404 });
	if (target.id === user.id) return NextResponse.json({ error: "You already own this item" }, { status: 400 });
	await db.insert(driveShares).values({ id: newId("dshr"), itemId: item.id, userId: target.id, role }).onConflictDoUpdate({ target: [driveShares.itemId, driveShares.userId], set: { role } });
	return NextResponse.json({ shares: await listShares(db, item.id) });
}

export async function removeShare(context: DriveContext, id: string, request: Request) {
	const owned = await loadOwnedItem(context, id);
	if (owned.error) return owned.error;
	const shareId = new URL(request.url).searchParams.get("shareId");
	if (!shareId) return NextResponse.json({ error: "Missing share" }, { status: 400 });
	await context.db.delete(driveShares).where(and(eq(driveShares.id, shareId), eq(driveShares.itemId, owned.item.id)));
	return NextResponse.json({ shares: await listShares(context.db, owned.item.id) });
}

/** Turns the "anyone with the link can view" URL on or off. Turning it off invalidates the old token. */
export async function setLink(context: DriveContext, id: string, request: Request) {
	const owned = await loadOwnedItem(context, id);
	if (owned.error) return owned.error;
	const { item } = owned;
	const body = await readJson(request) as { enabled?: unknown };
	// Without a boolean an empty or unreadable body used to switch a public link off.
	if (typeof body.enabled !== "boolean") return NextResponse.json({ error: "Invalid request" }, { status: 400 });
	const linkToken = body.enabled ? item.linkToken ?? `${newId()}${newId()}`.replace(/[^A-Za-z0-9]/g, "").slice(0, 32) : null;
	await context.db.update(driveItems).set({ linkToken }).where(eq(driveItems.id, id));
	return NextResponse.json({ linkToken });
}

/**
 * Trash, restore or permanently delete email attachments.
 *
 * - `trash` hides the attachment from the email and lists it in the Drive trash; it is purged after 30 days.
 * - `restore` puts it back on the email.
 * - `delete` removes the database row and the stored file for good, and only works on trashed attachments.
 *
 * The message itself is never touched. Read-only mailbox access is not enough for any of these.
 */
export async function changeAttachments({ env, db, user, mailboxIds = null }: DriveContext, request: Request) {
	const body = await readJson(request) as { action?: unknown; ids?: unknown };
	const ids = Array.isArray(body.ids) ? [...new Set(body.ids.filter((id): id is string => typeof id === "string"))] : [];
	if (body.action !== "trash" && body.action !== "restore" && body.action !== "delete") return NextResponse.json({ error: "Unknown action" }, { status: 400 });
	if (!ids.length || ids.length > MAX_BULK_ATTACHMENTS) return NextResponse.json({ error: "Select between 1 and 200 attachments" }, { status: 400 });

	const permitted: { id: string; r2Key: string; trashedAt: Date | null }[] = [];
	const accessCache = new Map<string, boolean>();
	let denied = 0;
	for (let index = 0; index < ids.length; index += 50) {
		const rows = await db
			.select({ id: messageAttachments.id, r2Key: messageAttachments.r2Key, trashedAt: messageAttachments.trashedAt, mailboxId: messages.mailboxId, userId: messages.userId })
			.from(messageAttachments)
			.innerJoin(messages, eq(messageAttachments.messageId, messages.id))
			.where(inArray(messageAttachments.id, ids.slice(index, index + 50)));
		for (const row of rows) {
			let allowed: boolean;
			if (!isMailboxInKeyScope(mailboxIds, row.mailboxId)) allowed = false;
			else if (!row.mailboxId) allowed = row.userId === user.id;
			else {
				if (!accessCache.has(row.mailboxId)) {
					const access = await getMailboxAccessLevel(db, user, row.mailboxId);
					accessCache.set(row.mailboxId, !!access && hasMailboxPermission(access.permission, "send_on_behalf"));
				}
				allowed = accessCache.get(row.mailboxId)!;
			}
			if (allowed) permitted.push({ id: row.id, r2Key: row.r2Key, trashedAt: row.trashedAt }); else denied += 1;
		}
	}
	if (denied && !permitted.length) return NextResponse.json({ error: "You cannot change these attachments" }, { status: 403 });

	let targets = permitted;
	if (body.action === "trash") targets = permitted.filter((row) => !row.trashedAt);
	else targets = permitted.filter((row) => row.trashedAt);
	const targetIds = targets.map((row) => row.id);

	for (let index = 0; index < targetIds.length; index += 50) {
		const slice = targetIds.slice(index, index + 50);
		if (body.action === "delete") await db.delete(messageAttachments).where(inArray(messageAttachments.id, slice));
		else await db.update(messageAttachments).set({ trashedAt: body.action === "trash" ? new Date() : null }).where(inArray(messageAttachments.id, slice));
	}
	if (body.action === "delete" && targets.length) await deleteUnreferencedObjects(env, db, targets.map((row) => row.r2Key), { attachmentIds: targetIds });
	return NextResponse.json({ count: targets.length, denied });
}

/** Streams an email attachment for the Drive preview, with range support and a CSP that lets PDFs render. */
export async function getAttachmentContent({ env, db, user, mailboxIds = null }: DriveContext, id: string, request: Request) {
	const [row] = await db.select({ messageId: messageAttachments.messageId }).from(messageAttachments).where(eq(messageAttachments.id, id)).limit(1);
	if (row && await messageOutsideKeyScope(db, mailboxIds, row.messageId)) return new Response("Not found", { status: 404 });
	const result = row ? await getAttachmentForUser(env, user, row.messageId, id) : null;
	if (!result) return new Response("Not found", { status: 404 });
	const { attachment } = result;
	const file: DriveRow = { id: attachment.id, ownerId: row.messageId, parentId: null, kind: "file", name: attachment.filename, r2Key: attachment.r2Key, size: attachment.size, contentType: attachment.contentType, uploadId: null, uploadPartSize: null, uploadFingerprint: null, linkToken: null, trashedAt: null, createdAt: attachment.createdAt, updatedAt: attachment.createdAt };
	return streamDriveFile(env, request, file, new URL(request.url).searchParams.get("download") === "1");
}
