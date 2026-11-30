import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtempSync, readdirSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "node_modules", "native-b6-test-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The v1 Drive routes and the web routes they share logic with run for real against an in-memory SQLite
// database and a directory-backed bucket (multipart uploads included). Only the environment lookup is stubbed.
await build({
	stdin: {
		contents: `
			export * as itemsV1 from "./src/app/api/v1/drive/items/route.ts";
			export * as itemV1 from "./src/app/api/v1/drive/items/[id]/route.ts";
			export * as bulkV1 from "./src/app/api/v1/drive/items/bulk/route.ts";
			export * as contentV1 from "./src/app/api/v1/drive/items/[id]/content/route.ts";
			export * as sharesV1 from "./src/app/api/v1/drive/items/[id]/shares/route.ts";
			export * as linkV1 from "./src/app/api/v1/drive/items/[id]/link/route.ts";
			export * as foldersV1 from "./src/app/api/v1/drive/folders/route.ts";
			export * as uploadV1 from "./src/app/api/v1/drive/upload/route.ts";
			export * as uploadPartV1 from "./src/app/api/v1/drive/upload/[id]/route.ts";
			export * as attachmentsV1 from "./src/app/api/v1/drive/attachments/route.ts";
			export * as attachmentContentV1 from "./src/app/api/v1/drive/attachments/[id]/content/route.ts";
			export * as itemsWeb from "./src/app/api/drive/items/route.ts";
			export * as itemWeb from "./src/app/api/drive/items/[id]/route.ts";
			export * as foldersWeb from "./src/app/api/drive/folders/route.ts";
			export * as uploadWeb from "./src/app/api/drive/upload/route.ts";
			export * as publicWeb from "./src/app/api/drive/public/[token]/route.ts";
			export { createDeviceKey } from "./src/lib/auth/device-keys.ts";
			export { createSession } from "./src/lib/auth/session.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { DRIVE_PART_BYTES, DRIVE_MAX_FILE_BYTES } from "./src/lib/drive/utils.ts";
			export { FileBucket } from "./server/runtime/file-bucket.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "native-b6-entry.ts",
	},
	outfile: join(outDir, "entry.mjs"),
	bundle: true,
	platform: "node",
	format: "esm",
	target: "node22",
	tsconfig: join(root, "tsconfig.json"),
	packages: "external",
	alias: { "next/headers": "next/headers.js", "cloudflare:workers": "./server/runtime/cloudflare-workers.ts" },
	plugins: [
		{
			name: "stubs",
			setup(builder) {
				const stubs = {
					"next/server": "export const NextResponse = { json: (data, init) => Response.json(data, init) };",
					"@/lib/cloudflare": "export function getEnv() { return globalThis.nativeB6Env; }",
				};
				builder.onResolve({ filter: /^(next\/server|@\/lib\/cloudflare)$/ }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({ contents: stubs[args.path], loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const m = await import(pathToFileURL(join(outDir, "entry.mjs")).href);
const ctx = (id) => ({ params: Promise.resolve({ id }) });
const MIB = 1024 * 1024;
const NOW = 1_700_000_000_000;

async function createFixture(t) {
	m.clearApiKeyVerificationCache();
	const database = new m.SqliteDatabase(":memory:");
	const bucketRoot = mkdtempSync(join(outDir, "bucket-"));
	const bucket = new m.FileBucket(bucketRoot);
	t.after(() => {
		database.db.close();
		m.clearApiKeyVerificationCache();
		delete globalThis.nativeB6Env;
		rmSync(bucketRoot, { recursive: true, force: true });
	});
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	const sql = database.db;
	const insertUser = sql.prepare("INSERT INTO users (id, email, name, password_hash, role, drive_enabled, is_primary_admin, created_at) VALUES (?, ?, ?, 'x', 'user', ?, 0, 1)");
	insertUser.run("owner", "owner@one.test", "Owner", 1);
	insertUser.run("editor", "editor@one.test", "Editor", 1);
	insertUser.run("viewer", "viewer@one.test", "Viewer", 1);
	insertUser.run("nodrive", "nodrive@one.test", "No Drive", 0);
	sql.prepare("INSERT INTO domains (id, user_id, hostname, zone_id, status, created_at) VALUES ('d1', 'owner', 'one.test', 'manual', 'active', 1)").run();
	const insertMailbox = sql.prepare("INSERT INTO mailboxes (id, user_id, domain_id, local_part, type, created_at) VALUES (?, 'owner', 'd1', ?, 'personal', 1)");
	insertMailbox.run("m-main", "owner");
	insertMailbox.run("m-work", "work");
	const insertMessage = sql.prepare("INSERT INTO messages (id, user_id, mailbox_id, direction, from_addr, to_addr, subject, status, thread_id, created_at) VALUES (?, 'owner', ?, 'inbound', 'news@list.test', 'owner@one.test', ?, 'received', null, ?)");
	insertMessage.run("msg-main", "m-main", "Report", NOW);
	insertMessage.run("msg-work", "m-work", "Invoice", NOW);
	const insertAttachment = sql.prepare("INSERT INTO message_attachments (id, message_id, filename, content_type, size, r2_key, disposition, created_at) VALUES (?, ?, ?, 'text/plain', ?, ?, 'attachment', 1)");
	insertAttachment.run("att-main", "msg-main", "report.txt", 11, "att/report.txt");
	insertAttachment.run("att-work", "msg-work", "invoice.txt", 12, "att/invoice.txt");
	await bucket.put("att/report.txt", "hello world", { httpMetadata: { contentType: "text/plain" } });
	await bucket.put("att/invoice.txt", "invoice data", { httpMetadata: { contentType: "text/plain" } });
	const env = { DB: database, BUCKET: bucket };
	globalThis.nativeB6Env = env;
	let counter = 0;
	return {
		sql,
		env,
		bucketRoot,
		/** A device key with the scopes, optionally limited to mailboxes; returns the secret. */
		async key(userId, scopes = ["jmap", "drive"], mailboxIds) {
			const { id, key } = await m.createDeviceKey(env, userId, `Phone ${(counter += 1)}`, scopes);
			if (mailboxIds) {
				sql.prepare("UPDATE api_keys SET mailbox_scope_enabled = 1 WHERE id = ?").run(id);
				for (const mailboxId of mailboxIds) sql.prepare("INSERT INTO mcp_key_mailboxes (key_id, mailbox_id) VALUES (?, ?)").run(id, mailboxId);
			}
			return key;
		},
		session: (userId) => m.createSession(env, userId),
	};
}

const call = (secret, path, method = "GET", body, headers = {}) =>
	new Request(`https://mail.example${path}`, {
		method,
		headers: { ...(secret ? { Authorization: `Bearer ${secret}` } : {}), ...(body === undefined ? {} : { "Content-Type": "application/json" }), ...headers },
		...(body === undefined ? {} : { body: JSON.stringify(body) }),
	});

/** A raw part body: a stream of `length` bytes generated on the fly, so a 64 MiB part never sits in memory. */
function patternStream(offset, length, hash) {
	let sent = 0;
	return new ReadableStream({
		pull(controller) {
			if (sent >= length) return controller.close();
			const chunk = new Uint8Array(Math.min(MIB, length - sent));
			for (let i = 0; i < chunk.length; i += 1) chunk[i] = (offset + sent + i) % 251;
			hash?.update(chunk);
			sent += chunk.length;
			controller.enqueue(chunk);
		},
	});
}
const partRequest = (secret, id, part, body, length) =>
	new Request(`https://mail.example/api/v1/drive/upload/${id}?part=${part}`, {
		method: "PUT",
		headers: { Authorization: `Bearer ${secret}`, "Content-Length": String(length) },
		body,
		duplex: "half",
	});
const bytes = (text) => new TextEncoder().encode(text);

async function uploadSmall(f, key, name, text, parentId) {
	const size = bytes(text).length;
	const init = await (await m.uploadV1.POST(call(key, "/api/v1/drive/upload", "POST", { name, size, contentType: "text/plain", ...(parentId ? { parentId } : {}) }))).json();
	assert.equal(init.parts, 1);
	const put = await m.uploadPartV1.PUT(partRequest(key, init.id, 1, bytes(text), size), ctx(init.id));
	assert.equal(put.status, 200);
	const done = await m.uploadPartV1.POST(call(key, `/api/v1/drive/upload/${init.id}`, "POST"), ctx(init.id));
	assert.equal(done.status, 200);
	return (await done.json()).item;
}

const normalize = (item) => ({ ...item, id: "-", updatedAt: "-", trashedAt: item.trashedAt ? "-" : null });

test("401 without or with a wrong key, on every route", async (t) => {
	await createFixture(t);
	const routes = [
		() => m.itemsV1.GET(call(undefined, "/api/v1/drive/items")),
		() => m.itemsV1.POST(call(undefined, "/api/v1/drive/items", "POST", { name: "x" })),
		() => m.foldersV1.GET(call(undefined, "/api/v1/drive/folders")),
		() => m.itemV1.PATCH(call(undefined, "/api/v1/drive/items/x", "PATCH", {}), ctx("x")),
		() => m.itemV1.DELETE(call(undefined, "/api/v1/drive/items/x", "DELETE"), ctx("x")),
		() => m.bulkV1.POST(call(undefined, "/api/v1/drive/items/bulk", "POST", {})),
		() => m.uploadV1.POST(call(undefined, "/api/v1/drive/upload", "POST", {})),
		() => m.uploadPartV1.PUT(call(undefined, "/api/v1/drive/upload/x?part=1", "PUT"), ctx("x")),
		() => m.uploadPartV1.POST(call(undefined, "/api/v1/drive/upload/x", "POST"), ctx("x")),
		() => m.uploadPartV1.DELETE(call(undefined, "/api/v1/drive/upload/x", "DELETE"), ctx("x")),
		() => m.contentV1.GET(call(undefined, "/api/v1/drive/items/x/content"), ctx("x")),
		() => m.sharesV1.GET(call(undefined, "/api/v1/drive/items/x/shares"), ctx("x")),
		() => m.sharesV1.POST(call(undefined, "/api/v1/drive/items/x/shares", "POST", {}), ctx("x")),
		() => m.sharesV1.DELETE(call(undefined, "/api/v1/drive/items/x/shares", "DELETE"), ctx("x")),
		() => m.linkV1.POST(call(undefined, "/api/v1/drive/items/x/link", "POST", {}), ctx("x")),
		() => m.attachmentsV1.POST(call(undefined, "/api/v1/drive/attachments", "POST", {})),
		() => m.attachmentContentV1.GET(call(undefined, "/api/v1/drive/attachments/x/content"), ctx("x")),
	];
	for (const run of routes) assert.equal((await run()).status, 401);
	assert.equal((await m.itemsV1.GET(call("ep_wrong", "/api/v1/drive/items"))).status, 401);
});

test("403 for a key without the drive scope, and for an account with Drive off", async (t) => {
	const f = await createFixture(t);
	const noScope = await f.key("owner", ["jmap", "settings"]);
	for (const response of [
		await m.itemsV1.GET(call(noScope, "/api/v1/drive/items")),
		await m.itemsV1.POST(call(noScope, "/api/v1/drive/items", "POST", { name: "x" })),
		await m.uploadV1.POST(call(noScope, "/api/v1/drive/upload", "POST", { name: "a", size: 1 })),
		await m.contentV1.GET(call(noScope, "/api/v1/drive/items/x/content"), ctx("x")),
		await m.attachmentContentV1.GET(call(noScope, "/api/v1/drive/attachments/att-main/content"), ctx("att-main")),
	]) {
		assert.equal(response.status, 403);
		assert.deepEqual(await response.json().catch(() => null), { error: "Forbidden" });
	}

	// A key that carries the scope but whose account has Drive switched off (the admin turned it off after login).
	const off = await f.key("nodrive");
	for (const response of [
		await m.itemsV1.GET(call(off, "/api/v1/drive/items")),
		await m.itemsV1.POST(call(off, "/api/v1/drive/items", "POST", { name: "x" })),
		await m.uploadV1.POST(call(off, "/api/v1/drive/upload", "POST", { name: "a", size: 1 })),
		await m.attachmentContentV1.GET(call(off, "/api/v1/drive/attachments/att-main/content"), ctx("att-main")),
	]) {
		assert.equal(response.status, 403);
		assert.deepEqual(await response.json(), { error: "Drive is disabled for this account" });
	}
	f.sql.prepare("UPDATE users SET drive_enabled = 0 WHERE id = 'owner'").run();
	const owner = await f.key("owner");
	assert.equal((await m.itemsV1.GET(call(owner, "/api/v1/drive/items"))).status, 403);
	f.sql.prepare("UPDATE users SET drive_enabled = 1 WHERE id = 'owner'").run();
	assert.equal((await m.itemsV1.GET(call(owner, "/api/v1/drive/items"))).status, 200);
});

test("parity: list, create folder, rename and trash answer the same on web and v1", async (t) => {
	const f = await createFixture(t);
	const key = await f.key("owner");
	const session = await f.session("owner");

	const web = await m.itemsWeb.POST(call(session, "/api/drive/items", "POST", { name: "  Docs  " }));
	const native = await m.itemsV1.POST(call(key, "/api/v1/drive/items", "POST", { name: "  Docs  " }));
	assert.equal(web.status, 200);
	assert.equal(native.status, 200);
	const webItem = (await web.json()).item;
	const nativeItem = (await native.json()).item;
	assert.deepEqual(normalize(nativeItem), normalize(webItem));
	assert.equal(nativeItem.name, "Docs");
	assert.equal(nativeItem.kind, "folder");
	assert.equal(nativeItem.role, "owner");
	assert.equal((await m.itemsV1.POST(call(key, "/api/v1/drive/items", "POST", { name: " " }))).status, 400);
	assert.equal((await m.itemsV1.POST(call(key, "/api/v1/drive/items", "POST", { name: "x", parentId: "nope" }))).status, 404);

	const nested = await (await m.itemsV1.POST(call(key, "/api/v1/drive/items", "POST", { name: "Inner", parentId: nativeItem.id }))).json();
	assert.equal(nested.item.parentId, nativeItem.id);

	for (const view of ["", "?view=my", "?q=doc", "?view=trash", `?parent=${nativeItem.id}`]) {
		const a = await (await m.itemsWeb.GET(call(session, `/api/drive/items${view}`))).json();
		const b = await (await m.itemsV1.GET(call(key, `/api/v1/drive/items${view}`))).json();
		assert.deepEqual(b, a, view || "default");
	}
	const listing = await (await m.itemsV1.GET(call(key, "/api/v1/drive/items"))).json();
	assert.deepEqual(listing.items.map((item) => item.name).sort(), ["Docs", "Docs"]);
	assert.equal(listing.role, "owner");
	assert.equal(listing.storageUsed, 0);
	assert.equal(listing.storageLimit, null);
	assert.deepEqual((await (await m.foldersV1.GET(call(key, "/api/v1/drive/folders"))).json()).folders.map((folder) => folder.name).sort(), ["Docs", "Docs", "Inner"]);
	assert.deepEqual(await (await m.foldersV1.GET(call(key, "/api/v1/drive/folders"))).json(), await (await m.foldersWeb.GET(call(session, "/api/drive/folders"))).json());

	// Rename, then trash and restore: the same result by either route, on its own folder.
	const renamedWeb = await (await m.itemWeb.PATCH(call(session, `/api/drive/items/${webItem.id}`, "PATCH", { name: "Papers" }), ctx(webItem.id))).json();
	const renamedNative = await (await m.itemV1.PATCH(call(key, `/api/v1/drive/items/${nativeItem.id}`, "PATCH", { name: "Papers" }), ctx(nativeItem.id))).json();
	assert.deepEqual(normalize(renamedNative.item), normalize(renamedWeb.item));
	assert.equal((await m.itemV1.PATCH(call(key, `/api/v1/drive/items/${nativeItem.id}`, "PATCH", { name: "/" }), ctx(nativeItem.id))).status, 400);
	assert.equal((await m.itemV1.PATCH(call(key, `/api/v1/drive/items/${nativeItem.id}`, "PATCH", { name: ".." }), ctx(nativeItem.id))).status, 400);
	const trashedWeb = await (await m.itemWeb.PATCH(call(session, `/api/drive/items/${webItem.id}`, "PATCH", { trashed: true }), ctx(webItem.id))).json();
	const trashedNative = await (await m.itemV1.PATCH(call(key, `/api/v1/drive/items/${nativeItem.id}`, "PATCH", { trashed: true }), ctx(nativeItem.id))).json();
	assert.ok(trashedNative.item.trashedAt);
	assert.equal(normalize(trashedNative.item).trashedAt, normalize(trashedWeb.item).trashedAt);
	const trash = await (await m.itemsV1.GET(call(key, "/api/v1/drive/items?view=trash"))).json();
	assert.equal(trash.items.length, 2);
	assert.equal(trash.role, "owner");
	const restored = await (await m.itemV1.PATCH(call(key, `/api/v1/drive/items/${nativeItem.id}`, "PATCH", { trashed: false }), ctx(nativeItem.id))).json();
	assert.equal(restored.item.trashedAt, null);
	assert.equal((await m.itemV1.PATCH(call(key, "/api/v1/drive/items/missing", "PATCH", { trashed: true }), ctx("missing"))).status, 404);
});

test("only the owner can share, restore or delete forever; an editor can only trash", async (t) => {
	const f = await createFixture(t);
	const owner = await f.key("owner");
	const editor = await f.key("editor");
	const viewer = await f.key("viewer");
	const file = await uploadSmall(f, owner, "plan.txt", "the plan");

	const shared = await m.sharesV1.POST(call(owner, `/api/v1/drive/items/${file.id}/shares`, "POST", { email: "Editor@One.test", role: "edit" }), ctx(file.id));
	assert.equal(shared.status, 200);
	assert.deepEqual((await shared.json()).shares.map((share) => [share.email, share.role]), [["editor@one.test", "edit"]]);
	await m.sharesV1.POST(call(owner, `/api/v1/drive/items/${file.id}/shares`, "POST", { email: "viewer@one.test" }), ctx(file.id));
	assert.equal((await m.sharesV1.POST(call(owner, `/api/v1/drive/items/${file.id}/shares`, "POST", { email: "owner@one.test" }), ctx(file.id))).status, 400);
	assert.equal((await m.sharesV1.POST(call(owner, `/api/v1/drive/items/${file.id}/shares`, "POST", { email: "ghost@one.test" }), ctx(file.id))).status, 404);
	assert.equal((await m.sharesV1.POST(call(owner, `/api/v1/drive/items/${file.id}/shares`, "POST", {}), ctx(file.id))).status, 400);
	const shares = await (await m.sharesV1.GET(call(owner, `/api/v1/drive/items/${file.id}/shares`), ctx(file.id))).json();
	assert.deepEqual(shares.shares.map((share) => share.role), ["edit", "view"]);

	// Neither the editor nor the viewer manage shares or the link: 404, like the web routes.
	for (const other of [editor, viewer]) {
		assert.equal((await m.sharesV1.GET(call(other, `/api/v1/drive/items/${file.id}/shares`), ctx(file.id))).status, 404);
		assert.equal((await m.sharesV1.POST(call(other, `/api/v1/drive/items/${file.id}/shares`, "POST", { email: "viewer@one.test", role: "edit" }), ctx(file.id))).status, 404);
		assert.equal((await m.sharesV1.DELETE(call(other, `/api/v1/drive/items/${file.id}/shares?shareId=${shares.shares[0].id}`, "DELETE"), ctx(file.id))).status, 404);
		assert.equal((await m.linkV1.POST(call(other, `/api/v1/drive/items/${file.id}/link`, "POST", { enabled: true }), ctx(file.id))).status, 404);
	}
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM drive_shares").get().n, 2);

	// The shared item shows up for the editor, with the right role; the viewer cannot rename.
	const sharedView = await (await m.itemsV1.GET(call(editor, "/api/v1/drive/items?view=shared"))).json();
	assert.deepEqual(sharedView.items.map((item) => [item.name, item.role]), [["plan.txt", "edit"]]);
	assert.equal((await m.itemV1.PATCH(call(viewer, `/api/v1/drive/items/${file.id}`, "PATCH", { name: "x" }), ctx(file.id))).status, 404);
	assert.equal((await m.itemV1.PATCH(call(editor, `/api/v1/drive/items/${file.id}`, "PATCH", { name: "plan v2.txt" }), ctx(file.id))).status, 200);
	assert.equal((await m.contentV1.GET(call(viewer, `/api/v1/drive/items/${file.id}/content`), ctx(file.id))).status, 200);

	// Trash: the editor may, but only the owner restores or deletes forever.
	assert.equal((await m.itemV1.DELETE(call(editor, `/api/v1/drive/items/${file.id}`, "DELETE"), ctx(file.id))).status, 404);
	assert.equal((await m.itemV1.DELETE(call(owner, `/api/v1/drive/items/${file.id}`, "DELETE"), ctx(file.id))).status, 409);
	assert.equal((await m.itemV1.PATCH(call(editor, `/api/v1/drive/items/${file.id}`, "PATCH", { trashed: true }), ctx(file.id))).status, 200);
	assert.equal((await m.itemV1.PATCH(call(editor, `/api/v1/drive/items/${file.id}`, "PATCH", { trashed: false }), ctx(file.id))).status, 403);
	assert.equal((await m.itemV1.DELETE(call(editor, `/api/v1/drive/items/${file.id}`, "DELETE"), ctx(file.id))).status, 404);
	assert.equal((await m.bulkV1.POST(call(editor, "/api/v1/drive/items/bulk", "POST", { action: "delete", ids: [file.id] }))).status, 403);
	assert.equal((await m.bulkV1.POST(call(editor, "/api/v1/drive/items/bulk", "POST", { action: "restore", ids: [file.id] }))).status, 403);
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM drive_items WHERE id = ?").get(file.id).n, 1);
	assert.equal((await m.itemV1.DELETE(call(owner, `/api/v1/drive/items/${file.id}`, "DELETE"), ctx(file.id))).status, 200);
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM drive_items WHERE id = ?").get(file.id).n, 0);
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM drive_shares").get().n, 0);
	assert.equal(await f.env.BUCKET.head(`drive/owner/${file.id}`), null);
});

test("bulk: move, trash, restore and delete; a folder cannot move into itself", async (t) => {
	const f = await createFixture(t);
	const owner = await f.key("owner");
	const folder = (await (await m.itemsV1.POST(call(owner, "/api/v1/drive/items", "POST", { name: "Box" }))).json()).item;
	const child = (await (await m.itemsV1.POST(call(owner, "/api/v1/drive/items", "POST", { name: "Child", parentId: folder.id }))).json()).item;
	const a = await uploadSmall(f, owner, "a.txt", "aaa");
	const b = await uploadSmall(f, owner, "b.txt", "bbb");
	const bulk = async (body) => m.bulkV1.POST(call(owner, "/api/v1/drive/items/bulk", "POST", body));

	assert.deepEqual(await (await bulk({ action: "move", ids: [a.id, b.id], parentId: folder.id })).json(), { count: 2 });
	assert.equal((await bulk({ action: "move", ids: [folder.id], parentId: child.id })).status, 400);
	assert.equal((await bulk({ action: "move", ids: [a.id], parentId: "missing" })).status, 404);
	assert.equal((await bulk({ action: "nope", ids: [a.id] })).status, 400);
	assert.equal((await bulk({ action: "trash", ids: [] })).status, 400);
	assert.equal((await bulk({ action: "trash", ids: ["missing"] })).status, 404);
	assert.deepEqual(await (await bulk({ action: "trash", ids: [a.id, b.id] })).json(), { count: 2 });
	assert.deepEqual(await (await bulk({ action: "restore", ids: [a.id] })).json(), { count: 1 });
	assert.deepEqual(await (await bulk({ action: "delete", ids: [a.id, b.id] })).json(), { count: 1 });
	assert.equal((await bulk({ action: "move", ids: [b.id], parentId: null })).status, 404);
	const listing = await (await m.itemsV1.GET(call(owner, `/api/v1/drive/items?parent=${folder.id}`))).json();
	assert.deepEqual(listing.items.map((item) => item.name).sort(), ["Child", "a.txt"]);
	assert.deepEqual(await (await bulk({ action: "move", ids: [a.id], parentId: null })).json(), { count: 1 });
	assert.deepEqual((await (await m.itemsV1.GET(call(owner, `/api/v1/drive/items?parent=${folder.id}`))).json()).items.map((item) => item.name), ["Child"]);
	assert.deepEqual(listing.path.map((crumb) => crumb.name), ["Box"]);
});

test("upload init to complete in several parts, with Range and ETag on download", async (t) => {
	const f = await createFixture(t);
	const owner = await f.key("owner");
	const text = "0123456789abcdefghij"; // 20 bytes
	const init = await (await m.uploadV1.POST(call(owner, "/api/v1/drive/upload", "POST", { name: "alphabet.txt", size: 20, contentType: "text/plain", fingerprint: "fp-1" }))).json();
	// The part size is a constant of the server (64 MiB) and is stored with the upload. A test cannot change the
	// constant, so the stored value is lowered the way a smaller deployment would have stored it.
	assert.equal(init.partSize, m.DRIVE_PART_BYTES);
	assert.equal(init.parts, 1);
	f.sql.prepare("UPDATE drive_items SET upload_part_size = 8 WHERE id = ?").run(init.id);
	const part = (n, from, to) => m.uploadPartV1.PUT(partRequest(owner, init.id, n, bytes(text.slice(from, to)), to - from), ctx(init.id));

	// The upload is not listed until it is complete.
	assert.deepEqual((await (await m.itemsV1.GET(call(owner, "/api/v1/drive/items"))).json()).items, []);
	assert.equal((await part(0, 0, 8)).status, 400);
	assert.equal((await part(4, 0, 8)).status, 400);
	assert.equal((await part(1, 0, 7)).status, 400);
	assert.equal((await part(3, 16, 19)).status, 400);
	assert.equal((await m.uploadPartV1.POST(call(owner, `/api/v1/drive/upload/${init.id}`, "POST"), ctx(init.id))).status, 409);
	for (const [n, from, to] of [[1, 0, 8], [2, 8, 16]]) assert.equal((await part(n, from, to)).status, 200);

	// Resume: the same file again gives the same upload and the parts already there.
	const resumed = await (await m.uploadV1.POST(call(owner, "/api/v1/drive/upload", "POST", { name: "alphabet.txt", size: 20, contentType: "text/plain", fingerprint: "fp-1" }))).json();
	assert.deepEqual(resumed, { id: init.id, partSize: 8, parts: 3, uploaded: [1, 2], resumed: true });
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM drive_items WHERE upload_id IS NOT NULL").get().n, 1);

	assert.equal((await m.uploadPartV1.POST(call(owner, `/api/v1/drive/upload/${init.id}`, "POST"), ctx(init.id))).status, 409);
	assert.equal((await part(3, 16, 20)).status, 200);
	const done = await m.uploadPartV1.POST(call(owner, `/api/v1/drive/upload/${init.id}`, "POST"), ctx(init.id));
	assert.equal(done.status, 200);
	const { item } = await done.json();
	assert.equal(item.name, "alphabet.txt");
	assert.equal(item.size, 20);
	assert.equal(item.role, "owner");
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM drive_upload_parts WHERE item_id = ?").get(init.id).n, 0);
	assert.equal((await m.uploadPartV1.POST(call(owner, `/api/v1/drive/upload/${init.id}`, "POST"), ctx(init.id))).status, 404);
	assert.equal((await (await m.itemsV1.GET(call(owner, "/api/v1/drive/items"))).json()).storageUsed, 20);

	// Download: full, with ETag, ranges and download=1.
	const full = await m.contentV1.GET(call(owner, `/api/v1/drive/items/${item.id}/content`), ctx(item.id));
	assert.equal(full.status, 200);
	assert.equal(await full.text(), text);
	assert.equal(full.headers.get("Accept-Ranges"), "bytes");
	assert.equal(full.headers.get("Content-Length"), "20");
	assert.equal(full.headers.get("Content-Type"), "text/plain");
	const etag = full.headers.get("ETag");
	assert.match(etag, /^"drv_.+"$/);
	const ranged = await m.contentV1.GET(call(owner, `/api/v1/drive/items/${item.id}/content`, "GET", undefined, { Range: "bytes=5-12" }), ctx(item.id));
	assert.equal(ranged.status, 206);
	assert.equal(ranged.headers.get("Content-Range"), "bytes 5-12/20");
	assert.equal(ranged.headers.get("Content-Length"), "8");
	assert.equal(ranged.headers.get("ETag"), etag);
	assert.equal(await ranged.text(), "56789abc");
	const open = await m.contentV1.GET(call(owner, `/api/v1/drive/items/${item.id}/content`, "GET", undefined, { Range: "bytes=15-" }), ctx(item.id));
	assert.equal(open.status, 206);
	assert.equal(await open.text(), "fghij");
	const suffix = await m.contentV1.GET(call(owner, `/api/v1/drive/items/${item.id}/content`, "GET", undefined, { Range: "bytes=-3" }), ctx(item.id));
	assert.equal(await suffix.text(), "hij");
	const bad = await m.contentV1.GET(call(owner, `/api/v1/drive/items/${item.id}/content`, "GET", undefined, { Range: "bytes=40-50" }), ctx(item.id));
	assert.equal(bad.status, 416);
	assert.equal(bad.headers.get("Content-Range"), "bytes */20");
	// If-Range with a stale ETag serves the whole file again.
	const stale = await m.contentV1.GET(call(owner, `/api/v1/drive/items/${item.id}/content`, "GET", undefined, { Range: "bytes=5-12", "If-Range": '"old"' }), ctx(item.id));
	assert.equal(stale.status, 200);
	assert.equal(await stale.text(), text);
	const fresh = await m.contentV1.GET(call(owner, `/api/v1/drive/items/${item.id}/content`, "GET", undefined, { Range: "bytes=0-1", "If-Range": etag }), ctx(item.id));
	assert.equal(fresh.status, 206);
	const download = await m.contentV1.GET(call(owner, `/api/v1/drive/items/${item.id}/content?download=1`), ctx(item.id));
	assert.equal(download.headers.get("Content-Type"), "application/octet-stream");
	assert.match(download.headers.get("Content-Disposition"), /^attachment; filename="alphabet.txt"/);
	assert.equal((await m.contentV1.GET(call(await f.key("viewer"), `/api/v1/drive/items/${item.id}/content`), ctx(item.id))).status, 404);
	assert.equal((await m.contentV1.GET(call(owner, "/api/v1/drive/items/missing/content"), ctx("missing"))).status, 404);
});

test("AC1: a 200 MiB file in 64 MiB parts, abort after part 2, resume from part 3", async (t) => {
	const f = await createFixture(t);
	const owner = await f.key("owner");
	const size = 200 * MIB;
	const hash = createHash("sha256");
	const request = { name: "big.bin", size, contentType: "application/octet-stream", fingerprint: "big-1" };
	const init = await (await m.uploadV1.POST(call(owner, "/api/v1/drive/upload", "POST", request))).json();
	assert.equal(init.partSize, 64 * MIB);
	assert.equal(init.parts, 4);
	assert.deepEqual(init.uploaded, []);

	// Every part is streamed in 1 MiB chunks: the test never holds a whole part (or file) in memory.
	const send = async (id, part) => {
		const offset = (part - 1) * 64 * MIB;
		const length = Math.min(64 * MIB, size - offset);
		return m.uploadPartV1.PUT(partRequest(owner, id, part, patternStream(offset, length, hash), length), ctx(id));
	};
	assert.equal((await send(init.id, 1)).status, 200);
	assert.equal((await send(init.id, 2)).status, 200);
	// A part of the wrong length is refused.
	assert.equal((await m.uploadPartV1.PUT(partRequest(owner, init.id, 3, patternStream(0, 10), 10), ctx(init.id))).status, 400);

	// The app goes away after part 2 and comes back with the same file.
	const resumed = await (await m.uploadV1.POST(call(owner, "/api/v1/drive/upload", "POST", request))).json();
	assert.equal(resumed.id, init.id);
	assert.equal(resumed.resumed, true);
	assert.deepEqual(resumed.uploaded.sort(), [1, 2]);
	assert.equal((await m.uploadPartV1.POST(call(owner, `/api/v1/drive/upload/${init.id}`, "POST"), ctx(init.id))).status, 409);
	assert.equal((await send(init.id, 3)).status, 200);
	assert.equal((await send(init.id, 4)).status, 200);
	const done = await m.uploadPartV1.POST(call(owner, `/api/v1/drive/upload/${init.id}`, "POST"), ctx(init.id));
	assert.equal(done.status, 200);
	const { item } = await done.json();
	assert.equal(item.size, size);

	// The stored bytes are the ones sent, checked while streaming the download.
	const response = await m.contentV1.GET(call(owner, `/api/v1/drive/items/${item.id}/content?download=1`), ctx(item.id));
	assert.equal(response.headers.get("Content-Length"), String(size));
	const received = createHash("sha256");
	let total = 0;
	for await (const chunk of response.body) { received.update(chunk); total += chunk.length; }
	assert.equal(total, size);
	assert.equal(received.digest("hex"), hash.digest("hex"));

	// A range across the first part boundary.
	const across = await m.contentV1.GET(call(owner, `/api/v1/drive/items/${item.id}/content`, "GET", undefined, { Range: `bytes=${64 * MIB - 2}-${64 * MIB + 1}` }), ctx(item.id));
	assert.equal(across.status, 206);
	assert.deepEqual([...new Uint8Array(await across.arrayBuffer())], [0, 1, 2, 3].map((i) => (64 * MIB - 2 + i) % 251));
});

test("abort discards the upload and its parts", async (t) => {
	const f = await createFixture(t);
	const owner = await f.key("owner");
	const editor = await f.key("editor");
	const init = await (await m.uploadV1.POST(call(owner, "/api/v1/drive/upload", "POST", { name: "x.txt", size: 12, fingerprint: "a" }))).json();
	f.sql.prepare("UPDATE drive_items SET upload_part_size = 4 WHERE id = ?").run(init.id);
	assert.equal((await m.uploadPartV1.PUT(partRequest(owner, init.id, 1, bytes("abcd"), 4), ctx(init.id))).status, 200);
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM drive_upload_parts").get().n, 1);
	// Somebody else cannot touch the upload.
	assert.equal((await m.uploadPartV1.DELETE(call(editor, `/api/v1/drive/upload/${init.id}`, "DELETE"), ctx(init.id))).status, 404);
	assert.equal((await m.uploadPartV1.PUT(partRequest(editor, init.id, 2, bytes("efgh"), 4), ctx(init.id))).status, 404);

	const aborted = await m.uploadPartV1.DELETE(call(owner, `/api/v1/drive/upload/${init.id}`, "DELETE"), ctx(init.id));
	assert.equal(aborted.status, 200);
	assert.deepEqual(await aborted.json(), { ok: true });
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM drive_items").get().n, 0);
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM drive_upload_parts").get().n, 0);
	assert.deepEqual(readdirSync(join(f.bucketRoot, ".multipart")), []);
	assert.equal((await m.uploadPartV1.PUT(partRequest(owner, init.id, 2, bytes("efgh"), 4), ctx(init.id))).status, 404);
	assert.equal((await m.uploadPartV1.DELETE(call(owner, `/api/v1/drive/upload/${init.id}`, "DELETE"), ctx(init.id))).status, 404);
	// A fresh start with the same fingerprint is a new upload, not a resume.
	const again = await (await m.uploadV1.POST(call(owner, "/api/v1/drive/upload", "POST", { name: "x.txt", size: 12, fingerprint: "a" }))).json();
	assert.notEqual(again.id, init.id);
	assert.equal(again.resumed, undefined);
	assert.deepEqual(again.uploaded, []);
});

test("AC2: quota and size limits answer 413 like the web route", async (t) => {
	const f = await createFixture(t);
	const owner = await f.key("owner");
	const session = await f.session("owner");
	f.sql.prepare("INSERT INTO app_settings (id, drive_storage_limit_bytes, updated_at) VALUES ('default', 1000, 1) ON CONFLICT (id) DO UPDATE SET drive_storage_limit_bytes = 1000").run();
	const start = (size) => ({ name: "q.bin", size });

	const native = await m.uploadV1.POST(call(owner, "/api/v1/drive/upload", "POST", start(2000)));
	const web = await m.uploadWeb.POST(call(session, "/api/drive/upload", "POST", start(2000)));
	assert.equal(native.status, 413);
	assert.equal(web.status, 413);
	assert.deepEqual(await native.json(), await web.json());
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM drive_items").get().n, 0);
	assert.equal((await m.uploadV1.POST(call(owner, "/api/v1/drive/upload", "POST", start(600)))).status, 200);
	// What the open upload will take counts: 600 + 600 is over the 1000 byte limit.
	assert.equal((await m.uploadV1.POST(call(owner, "/api/v1/drive/upload", "POST", { name: "q2.bin", size: 600 }))).status, 413);
	const listing = await (await m.itemsV1.GET(call(owner, "/api/v1/drive/items"))).json();
	assert.equal(listing.storageLimit, 1000);
	assert.equal(listing.storageUsed, 600);

	const tooLarge = await m.uploadV1.POST(call(owner, "/api/v1/drive/upload", "POST", start(m.DRIVE_MAX_FILE_BYTES + 1)));
	assert.equal(tooLarge.status, 413);
	assert.deepEqual(await tooLarge.json(), { error: "File is too large" });
	for (const size of [-1, 1.5, "10", null]) assert.equal((await m.uploadV1.POST(call(owner, "/api/v1/drive/upload", "POST", { name: "x", size }))).status, 400);
	// An empty file is stored at once.
	const empty = await (await m.uploadV1.POST(call(owner, "/api/v1/drive/upload", "POST", { name: "empty.txt", size: 0 }))).json();
	assert.equal(empty.complete, true);
	assert.equal(empty.item.size, 0);
});

test("public link toggle: owner only, stable token, off invalidates it", async (t) => {
	const f = await createFixture(t);
	const owner = await f.key("owner");
	const file = await uploadSmall(f, owner, "public.txt", "for everyone");
	const link = (body) => m.linkV1.POST(call(owner, `/api/v1/drive/items/${file.id}/link`, "POST", body), ctx(file.id));
	const pub = (token, query = "") => m.publicWeb.GET(call(undefined, `/api/drive/public/${token}${query}`), { params: Promise.resolve({ token }) });

	const on = await (await link({ enabled: true })).json();
	assert.match(on.linkToken, /^[A-Za-z0-9]{32}$/);
	assert.deepEqual(await (await link({ enabled: true })).json(), on);
	const shares = await (await m.sharesV1.GET(call(owner, `/api/v1/drive/items/${file.id}/shares`), ctx(file.id))).json();
	assert.equal(shares.linkToken, on.linkToken);
	const listed = await (await m.itemsV1.GET(call(owner, "/api/v1/drive/items"))).json();
	assert.equal(listed.items[0].linkToken, on.linkToken);
	assert.equal(listed.items[0].shared, true);
	assert.equal((await pub(on.linkToken)).status, 200);
	assert.equal(await (await pub(on.linkToken, "?content=1")).text(), "for everyone");

	assert.deepEqual(await (await link({ enabled: false })).json(), { linkToken: null });
	assert.equal((await pub(on.linkToken)).status, 404);
	const second = await (await link({ enabled: true })).json();
	assert.notEqual(second.linkToken, on.linkToken);
	// A body without a boolean `enabled` (empty or unreadable) is refused and leaves the link as it is.
	assert.equal((await link({})).status, 400);
	const broken = new Request(`https://mail.example/api/v1/drive/items/${file.id}/link`, {
		method: "POST", headers: { Authorization: `Bearer ${owner}`, "Content-Type": "application/json" }, body: "{",
	});
	assert.equal((await m.linkV1.POST(broken, ctx(file.id))).status, 400);
	assert.equal((await (await m.sharesV1.GET(call(owner, `/api/v1/drive/items/${file.id}/shares`), ctx(file.id))).json()).linkToken, second.linkToken);
	assert.deepEqual(await (await link({ enabled: false })).json(), { linkToken: null });

	// Changing an item needs a name or a trash state; an empty or unreadable body is refused.
	assert.equal((await m.itemV1.PATCH(call(owner, `/api/v1/drive/items/${file.id}`, "PATCH", {}), ctx(file.id))).status, 400);
	const brokenPatch = new Request(`https://mail.example/api/v1/drive/items/${file.id}`, {
		method: "PATCH", headers: { Authorization: `Bearer ${owner}`, "Content-Type": "application/json" }, body: "{",
	});
	assert.equal((await m.itemV1.PATCH(brokenPatch, ctx(file.id))).status, 400);

	// A trashed item cannot have its link changed.
	await m.itemV1.PATCH(call(owner, `/api/v1/drive/items/${file.id}`, "PATCH", { trashed: true }), ctx(file.id));
	assert.equal((await link({ enabled: true })).status, 404);
});

test("email attachments: list, stream, trash and restore, and a mailbox-restricted key", async (t) => {
	const f = await createFixture(t);
	const owner = await f.key("owner");
	const restricted = await f.key("owner", ["jmap", "drive"], ["m-main"]);
	const session = await f.session("owner");

	const listed = await (await m.itemsV1.GET(call(owner, "/api/v1/drive/items?view=attachments"))).json();
	assert.deepEqual(listed.items.map((item) => item.id).sort(), ["att-main", "att-work"]);
	assert.equal(listed.role, "view");
	assert.deepEqual(await (await m.itemsWeb.GET(call(session, "/api/drive/items?view=attachments"))).json(), listed);
	assert.equal(listed.items.find((item) => item.id === "att-main").source.canDelete, true);

	const content = await m.attachmentContentV1.GET(call(owner, "/api/v1/drive/attachments/att-main/content"), ctx("att-main"));
	assert.equal(content.status, 200);
	assert.equal(await content.text(), "hello world");
	const ranged = await m.attachmentContentV1.GET(call(owner, "/api/v1/drive/attachments/att-main/content", "GET", undefined, { Range: "bytes=6-10" }), ctx("att-main"));
	assert.equal(ranged.status, 206);
	assert.equal(await ranged.text(), "world");
	assert.equal((await m.attachmentContentV1.GET(call(await f.key("viewer"), "/api/v1/drive/attachments/att-main/content"), ctx("att-main"))).status, 404);
	assert.equal((await m.attachmentContentV1.GET(call(owner, "/api/v1/drive/attachments/missing/content"), ctx("missing"))).status, 404);

	// A key limited to m-main sees only that mailbox's attachments and cannot reach the other one.
	const own = await (await m.itemsV1.GET(call(restricted, "/api/v1/drive/items?view=attachments"))).json();
	assert.deepEqual(own.items.map((item) => item.id), ["att-main"]);
	assert.equal((await m.attachmentContentV1.GET(call(restricted, "/api/v1/drive/attachments/att-main/content"), ctx("att-main"))).status, 200);
	assert.equal((await m.attachmentContentV1.GET(call(restricted, "/api/v1/drive/attachments/att-work/content"), ctx("att-work"))).status, 404);
	const denied = await m.attachmentsV1.POST(call(restricted, "/api/v1/drive/attachments", "POST", { action: "trash", ids: ["att-work"] }));
	assert.equal(denied.status, 403);
	assert.equal(f.sql.prepare("SELECT trashed_at FROM message_attachments WHERE id = 'att-work'").get().trashed_at, null);
	assert.deepEqual(await (await m.attachmentsV1.POST(call(restricted, "/api/v1/drive/attachments", "POST", { action: "trash", ids: ["att-main", "att-work"] }))).json(), { count: 1, denied: 1 });
	assert.deepEqual(await (await m.attachmentsV1.POST(call(owner, "/api/v1/drive/attachments", "POST", { action: "restore", ids: ["att-main"] }))).json(), { count: 1, denied: 0 });

	// Trash, list in the trash view, delete forever (only trashed ones).
	assert.deepEqual(await (await m.attachmentsV1.POST(call(owner, "/api/v1/drive/attachments", "POST", { action: "delete", ids: ["att-work"] }))).json(), { count: 0, denied: 0 });
	assert.deepEqual(await (await m.attachmentsV1.POST(call(owner, "/api/v1/drive/attachments", "POST", { action: "trash", ids: ["att-work"] }))).json(), { count: 1, denied: 0 });
	const trash = await (await m.itemsV1.GET(call(owner, "/api/v1/drive/items?view=trash"))).json();
	assert.deepEqual(trash.items.map((item) => item.id), ["att-work"]);
	assert.equal((await m.attachmentContentV1.GET(call(owner, "/api/v1/drive/attachments/att-work/content"), ctx("att-work"))).status, 404);
	assert.deepEqual(await (await m.attachmentsV1.POST(call(owner, "/api/v1/drive/attachments", "POST", { action: "delete", ids: ["att-work"] }))).json(), { count: 1, denied: 0 });
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM message_attachments WHERE id = 'att-work'").get().n, 0);
	assert.equal(await f.env.BUCKET.head("att/invoice.txt"), null);
	assert.equal((await m.attachmentsV1.POST(call(owner, "/api/v1/drive/attachments", "POST", { action: "nope", ids: ["att-main"] }))).status, 400);
	assert.equal((await m.attachmentsV1.POST(call(owner, "/api/v1/drive/attachments", "POST", { action: "trash", ids: [] }))).status, 400);
});

test("a user cannot see or change another user's items", async (t) => {
	const f = await createFixture(t);
	const owner = await f.key("owner");
	const editor = await f.key("editor");
	const file = await uploadSmall(f, owner, "private.txt", "secret");
	assert.deepEqual((await (await m.itemsV1.GET(call(editor, "/api/v1/drive/items"))).json()).items, []);
	assert.equal((await m.contentV1.GET(call(editor, `/api/v1/drive/items/${file.id}/content`), ctx(file.id))).status, 404);
	assert.equal((await m.itemV1.PATCH(call(editor, `/api/v1/drive/items/${file.id}`, "PATCH", { name: "mine" }), ctx(file.id))).status, 404);
	assert.equal((await m.bulkV1.POST(call(editor, "/api/v1/drive/items/bulk", "POST", { action: "trash", ids: [file.id] }))).status, 403);
	assert.equal((await m.itemsV1.POST(call(editor, "/api/v1/drive/items", "POST", { name: "in theirs", parentId: file.id }))).status, 404);
	const folder = (await (await m.itemsV1.POST(call(owner, "/api/v1/drive/items", "POST", { name: "Team" }))).json()).item;
	assert.equal((await m.uploadV1.POST(call(editor, "/api/v1/drive/upload", "POST", { name: "x", size: 1, parentId: folder.id }))).status, 404);
});
