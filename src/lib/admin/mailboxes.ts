import { and, asc, eq, isNull, ne, or } from "drizzle-orm";
import { NextResponse } from "next/server";
import { z } from "zod";
import { getDb } from "@/db";
import { domains, mailboxAccess, mailboxAliases, mailboxes, messages, users } from "@/db/schema";
import { selectMailboxById } from "@/app/api/mailboxes/[id]/utils";
import { getSharedMailboxForAdmin } from "@/app/api/mailboxes/[id]/access/utils";
import { deleteEmailRoutingRuleForAddress, ensureEmailRoutingRuleToWorker } from "@/lib/cloudflare-api";
import { newId } from "@/lib/ids";
import { getLicenseEntitlements } from "@/lib/licenses/service";
import { createAuditLog } from "@/lib/mailboxes/audit";
import { ensureMailboxDomainRouting, removeMailboxDomainRouting } from "@/lib/mailboxes/domain-addresses";
import { getMailboxSettingsAccess } from "@/lib/mailboxes/settings-access";
import { getMailboxStorageSummary } from "@/lib/mailboxes/storage-usage";
import { isPrimaryMailbox } from "@/lib/profile/identity-utils";
import { createMailboxAliasSchema, mailboxAccessSchema, mailboxSchema } from "@/lib/validators";
import type { AdminActor } from "./accounts";

/**
 * Mailbox administration behind both the web routes (`/api/mailboxes/**`) and the native app routes
 * (`/api/v1/admin/mailboxes/**`). Callers have already authenticated the user (and, where the web
 * route does, checked the sharing licence); permissions, validation, audit entries and stored
 * results live here.
 */

export async function createMailbox(env: CloudflareEnv, user: AdminActor, request: Request) {
	const parsed = mailboxSchema.safeParse(await request.json().catch(() => null));
	if (!parsed.success) {
		return NextResponse.json({ error: parsed.error.flatten() }, { status: 400 });
	}

	const db = getDb(env);
	const mailboxType = parsed.data.type ?? "personal";
	if (mailboxType === "shared") {
		const entitlements = await getLicenseEntitlements(env);
		if (user.role !== "admin" || !entitlements.canShareMailboxes) {
			return NextResponse.json({ error: "A Team license is required to create shared inboxes" }, { status: 403 });
		}
	}
	const ownerUserId = mailboxType === "shared" ? user.id : parsed.data.ownerUserId ?? user.id;
	if (ownerUserId !== user.id) {
		if (user.role !== "admin") {
			return NextResponse.json({ error: "Forbidden" }, { status: 403 });
		}
		const [owner] = await db
			.select({ id: users.id })
			.from(users)
			.where(and(eq(users.id, ownerUserId), eq(users.createdByUserId, user.id)))
			.limit(1);
		if (!owner) return NextResponse.json({ error: "Account not found" }, { status: 404 });
	}
	const [domain] = await db
		.select()
		.from(domains)
		.where(eq(domains.id, parsed.data.domainId))
		.limit(1);
	const canUseDomain = domain && (
		domain.userId === user.id ||
		(user.canManageMailboxes && !!user.createdByUserId && domain.userId === user.createdByUserId)
	);
	if (!canUseDomain) {
		return NextResponse.json({ error: "Domain not found" }, { status: 404 });
	}

	const localPart = parsed.data.localPart.toLowerCase();
	const [existing] = await db
		.select()
		.from(mailboxes)
		.where(and(eq(mailboxes.domainId, domain.id), eq(mailboxes.localPart, localPart)))
		.limit(1);
	if (existing) {
		return NextResponse.json({ error: "Mailbox already exists" }, { status: 409 });
	}
	const [existingAlias] = await db
		.select({ id: mailboxAliases.id })
		.from(mailboxAliases)
		.where(and(eq(mailboxAliases.domainId, domain.id), eq(mailboxAliases.localPart, localPart)))
		.limit(1);
	if (existingAlias) {
		return NextResponse.json({ error: "An alias already uses this address" }, { status: 409 });
	}

	const id = newId("mbx");
	await db.insert(mailboxes).values({
		id,
		userId: ownerUserId,
		domainId: parsed.data.domainId,
		localPart,
		displayName: parsed.data.displayName,
		type: mailboxType,
		useAllDomains: false,
	});
	try {
		await ensureMailboxDomainRouting(env, db, { id, domainId: domain.id, localPart, useAllDomains: false });
	} catch (err) {
		await db.delete(mailboxes).where(eq(mailboxes.id, id));
		const message = err instanceof Error ? err.message : "Failed to create Cloudflare routing rule";
		return NextResponse.json({ error: message }, { status: 502 });
	}

	const address = `${localPart}@${domain.hostname}`;

	return NextResponse.json({
		id,
		address,
		type: mailboxType,
	});
}

export async function deleteMailbox(env: CloudflareEnv, user: AdminActor, id: string) {
	const db = getDb(env);
	const [mailbox] = await db.select().from(mailboxes).where(eq(mailboxes.id, id)).limit(1);
	if (!mailbox) return NextResponse.json({ error: "Mailbox not found" }, { status: 404 });

	let allowed = mailbox.userId === user.id && user.canManageMailboxes;
	if (!allowed && user.role === "admin") {
		const [owner] = await db.select({ createdByUserId: users.createdByUserId }).from(users).where(eq(users.id, mailbox.userId)).limit(1);
		allowed = mailbox.userId === user.id || owner?.createdByUserId === user.id;
	}
	if (!allowed) return NextResponse.json({ error: "Forbidden" }, { status: 403 });

	try {
		await removeMailboxDomainRouting(env, db, {
			id: mailbox.id,
			domainId: mailbox.domainId,
			localPart: mailbox.localPart,
			useAllDomains: mailbox.useAllDomains,
		});
	} catch (err) {
		const message = err instanceof Error ? err.message : "Failed to remove Cloudflare routing rule";
		return NextResponse.json({ error: message }, { status: 502 });
	}

	await db.delete(mailboxes).where(eq(mailboxes.id, id));
	return NextResponse.json({ ok: true });
}

export async function getMailboxStorage(env: CloudflareEnv, user: AdminActor, id: string, detail: boolean) {
	const access = await getMailboxSettingsAccess(env, user, id);
	if (!access?.canRead) return NextResponse.json({ error: "Mailbox not found" }, { status: 404 });
	const summary = await getMailboxStorageSummary(env, id, { detail });
	if (!summary) return NextResponse.json({ error: "Mailbox not found" }, { status: 404 });
	return NextResponse.json({ storage: { ...summary, canEditLimits: user.role === "admin" && access.canManage } }, { headers: { "Cache-Control": "no-store" } });
}

// Ownership

const ownershipSchema = z.discriminatedUnion("type", [
	/** A team mailbox: the admin making the change owns it and can share it; a previous personal owner keeps full access. */
	z.object({ type: z.literal("shared") }),
	/** One person's mailbox. Shared access to it ends. */
	z.object({ type: z.literal("personal"), ownerUserId: z.string().min(1).max(64) }),
]);

/** The accounts an admin may give a mailbox to: the same ones they may share with, plus themselves. */
function eligibleOwners(adminId: string) {
	return and(eq(users.disabled, false), isNull(users.deletedAt), or(eq(users.createdByUserId, adminId), eq(users.id, adminId)));
}

/** What the admin may do with this mailbox's type and owner, and who could own it. */
export async function getMailboxOwnership(env: CloudflareEnv, admin: AdminActor, id: string) {
	const db = getDb(env);
	const [mailbox] = await selectMailboxById(db, id);
	if (!mailbox) return NextResponse.json({ error: "Mailbox not found" }, { status: 404 });
	const primary = mailbox.type === "personal" && isPrimaryMailbox(mailbox, mailbox.ownerEmail);
	const accounts = await db
		.select({ id: users.id, name: users.name, email: users.email })
		.from(users)
		.where(eligibleOwners(admin.id))
		.orderBy(asc(users.name));
	return NextResponse.json({
		type: mailbox.type,
		ownerUserId: mailbox.userId,
		ownerName: mailbox.ownerName,
		ownerEmail: mailbox.ownerEmail,
		isPrimary: primary,
		canChange: !primary && (mailbox.type === "personal" || mailbox.userId === admin.id),
		accounts,
	});
}

/**
 * Turns a personal mailbox into a shared one, or gives a mailbox to one person. The primary mailbox
 * of an account (the one at its sign-in address) is that account's identity and cannot be moved.
 */
export async function changeMailboxOwnership(env: CloudflareEnv, admin: AdminActor, id: string, request: Request) {
	const parsed = ownershipSchema.safeParse(await request.json().catch(() => null));
	if (!parsed.success) return NextResponse.json({ error: "Choose a valid mailbox type" }, { status: 400 });

	const db = getDb(env);
	const [mailbox] = await selectMailboxById(db, id);
	if (!mailbox) return NextResponse.json({ error: "Mailbox not found" }, { status: 404 });
	if (mailbox.type === "personal" && isPrimaryMailbox(mailbox, mailbox.ownerEmail)) {
		return NextResponse.json({ error: "The primary mailbox of an account cannot be shared or moved" }, { status: 409 });
	}
	// A shared mailbox can only be changed by the admin who manages it, as with its sharing settings.
	if (mailbox.type === "shared" && mailbox.userId !== admin.id) {
		return NextResponse.json({ error: "Mailbox not found" }, { status: 404 });
	}

	const previousOwnerId = mailbox.userId;
	if (parsed.data.type === "shared") {
		if (mailbox.type === "shared") return NextResponse.json({ ok: true });
		await db.update(mailboxes).set({ type: "shared", userId: admin.id }).where(eq(mailboxes.id, id));
		if (previousOwnerId !== admin.id) {
			await db
				.insert(mailboxAccess)
				.values({ id: newId("mac"), mailboxId: id, userId: previousOwnerId, permission: "full_access", createdByUserId: admin.id })
				.onConflictDoUpdate({ target: [mailboxAccess.mailboxId, mailboxAccess.userId], set: { permission: "full_access", createdByUserId: admin.id } });
			// Received and sent mail now belongs to the team owner; the previous owner's own drafts stay theirs.
			await db.update(messages).set({ userId: admin.id }).where(and(eq(messages.mailboxId, id), ne(messages.status, "draft")));
		}
	} else {
		const ownerUserId = parsed.data.ownerUserId;
		const [owner] = await db
			.select({ id: users.id })
			.from(users)
			.where(and(eq(users.id, ownerUserId), eligibleOwners(admin.id)))
			.limit(1);
		if (!owner) return NextResponse.json({ error: "Account not found" }, { status: 404 });
		if (mailbox.type === "personal" && previousOwnerId === owner.id) return NextResponse.json({ ok: true });
		await db.update(mailboxes).set({ type: "personal", userId: owner.id }).where(eq(mailboxes.id, id));
		await db.delete(mailboxAccess).where(eq(mailboxAccess.mailboxId, id));
		// The new owner is the only one with access now, so every message moves with the mailbox.
		await db.update(messages).set({ userId: owner.id }).where(eq(messages.mailboxId, id));
	}

	await createAuditLog(env, {
		actorUserId: admin.id,
		targetUserId: parsed.data.type === "personal" ? parsed.data.ownerUserId : previousOwnerId,
		mailboxId: id,
		action: "mailbox.ownership_changed",
		metadata: { from: { type: mailbox.type, ownerUserId: previousOwnerId }, to: parsed.data },
	});
	return NextResponse.json({ ok: true });
}

// Sharing

export async function listMailboxAccess(env: CloudflareEnv, admin: AdminActor, id: string) {
	const db = getDb(env);
	const mailbox = await getSharedMailboxForAdmin(db, id, admin.id);
	if (!mailbox) return NextResponse.json({ error: "Shared inbox not found" }, { status: 404 });

	const [members, availableUsers] = await Promise.all([
		db
			.select({
				id: mailboxAccess.id,
				userId: mailboxAccess.userId,
				userEmail: users.email,
				userName: users.name,
				permission: mailboxAccess.permission,
				createdAt: mailboxAccess.createdAt,
			})
			.from(mailboxAccess)
			.innerJoin(users, eq(mailboxAccess.userId, users.id))
			.where(eq(mailboxAccess.mailboxId, id)),
		db
			.select({ id: users.id, email: users.email, name: users.name, role: users.role })
			.from(users)
			.where(and(eq(users.createdByUserId, admin.id), eq(users.disabled, false))),
	]);

	return NextResponse.json({ members, availableUsers });
}

export async function grantMailboxAccess(env: CloudflareEnv, admin: AdminActor, id: string, request: Request) {
	const parsed = mailboxAccessSchema.safeParse(await request.json().catch(() => null));
	if (!parsed.success) return NextResponse.json({ error: "Choose a valid account" }, { status: 400 });
	const db = getDb(env);
	const mailbox = await getSharedMailboxForAdmin(db, id, admin.id);
	if (!mailbox) return NextResponse.json({ error: "Shared inbox not found" }, { status: 404 });
	const [user] = await db
		.select({ id: users.id })
		.from(users)
		.where(and(eq(users.id, parsed.data.userId), eq(users.createdByUserId, admin.id), eq(users.disabled, false)))
		.limit(1);
	if (!user) return NextResponse.json({ error: "Account not found" }, { status: 404 });

	await db
		.insert(mailboxAccess)
		.values({
			id: newId("mac"),
			mailboxId: id,
			userId: user.id,
			permission: parsed.data.permission,
			createdByUserId: admin.id,
		})
		.onConflictDoUpdate({
			target: [mailboxAccess.mailboxId, mailboxAccess.userId],
			set: { permission: parsed.data.permission, createdByUserId: admin.id },
		});
	return NextResponse.json({ ok: true });
}

export async function revokeMailboxAccess(env: CloudflareEnv, admin: AdminActor, id: string, userId: string | null) {
	if (!userId) return NextResponse.json({ error: "Account is required" }, { status: 400 });
	const db = getDb(env);
	const mailbox = await getSharedMailboxForAdmin(db, id, admin.id);
	if (!mailbox) return NextResponse.json({ error: "Shared inbox not found" }, { status: 404 });
	await db
		.delete(mailboxAccess)
		.where(and(eq(mailboxAccess.mailboxId, id), eq(mailboxAccess.userId, userId)));
	return NextResponse.json({ ok: true });
}

// Aliases

async function getManagedMailbox(env: CloudflareEnv, user: AdminActor, mailboxId: string) {
	const access = await getMailboxSettingsAccess(env, user, mailboxId);
	if (!access?.canManage) return null;
	const db = getDb(env);
	const [mailbox] = await db
		.select({ id: mailboxes.id, domainId: mailboxes.domainId, localPart: mailboxes.localPart })
		.from(mailboxes)
		.where(eq(mailboxes.id, mailboxId))
		.limit(1);
	return mailbox ?? null;
}

async function getDomainOwnerId(db: ReturnType<typeof getDb>, domainId: string) {
	const [domain] = await db
		.select({ userId: domains.userId })
		.from(domains)
		.where(eq(domains.id, domainId))
		.limit(1);
	return domain?.userId ?? null;
}

function listMailboxAliases(db: ReturnType<typeof getDb>, mailboxId: string) {
	return db
		.select({
			id: mailboxAliases.id,
			domainId: mailboxAliases.domainId,
			localPart: mailboxAliases.localPart,
			hostname: domains.hostname,
			createdAt: mailboxAliases.createdAt,
		})
		.from(mailboxAliases)
		.innerJoin(domains, eq(mailboxAliases.domainId, domains.id))
		.where(eq(mailboxAliases.mailboxId, mailboxId));
}

export async function listAliases(env: CloudflareEnv, user: AdminActor, id: string) {
	const db = getDb(env);
	const mailbox = await getManagedMailbox(env, user, id);
	if (!mailbox) return NextResponse.json({ error: "Mailbox not found" }, { status: 404 });

	const ownerId = await getDomainOwnerId(db, mailbox.domainId);
	const [aliases, availableDomains] = await Promise.all([
		listMailboxAliases(db, id),
		ownerId
			? db
					.select({ id: domains.id, hostname: domains.hostname })
					.from(domains)
					.where(and(eq(domains.userId, ownerId), eq(domains.status, "active")))
			: Promise.resolve([]),
	]);

	return NextResponse.json({ aliases, availableDomains });
}

export async function addAlias(env: CloudflareEnv, user: AdminActor, id: string, request: Request) {
	const parsed = createMailboxAliasSchema.safeParse(await request.json().catch(() => null));
	if (!parsed.success) {
		return NextResponse.json({ error: "Enter a valid alias username and domain" }, { status: 400 });
	}

	const db = getDb(env);
	const mailbox = await getManagedMailbox(env, user, id);
	if (!mailbox) return NextResponse.json({ error: "Mailbox not found" }, { status: 404 });

	const ownerId = await getDomainOwnerId(db, mailbox.domainId);
	const [domain] = ownerId
		? await db
				.select({ id: domains.id, hostname: domains.hostname, zoneId: domains.zoneId })
				.from(domains)
				.where(and(
					eq(domains.id, parsed.data.domainId),
					eq(domains.userId, ownerId),
					eq(domains.status, "active"),
				))
				.limit(1)
		: [];
	if (!domain) return NextResponse.json({ error: "Domain not found" }, { status: 404 });

	const { localPart } = parsed.data;
	const [existingMailbox] = await db
		.select({ id: mailboxes.id })
		.from(mailboxes)
		.where(and(eq(mailboxes.domainId, domain.id), eq(mailboxes.localPart, localPart)))
		.limit(1);
	if (existingMailbox) {
		return NextResponse.json({ error: "A mailbox already uses this address" }, { status: 409 });
	}
	const [existingAlias] = await db
		.select({ id: mailboxAliases.id })
		.from(mailboxAliases)
		.where(and(eq(mailboxAliases.domainId, domain.id), eq(mailboxAliases.localPart, localPart)))
		.limit(1);
	if (existingAlias) {
		return NextResponse.json({ error: "An alias already uses this address" }, { status: 409 });
	}

	const aliasId = newId("als");
	const inserted = await db
		.insert(mailboxAliases)
		.values({
			id: aliasId,
			mailboxId: id,
			domainId: domain.id,
			localPart,
		})
		.onConflictDoNothing()
		.returning({ id: mailboxAliases.id });
	if (inserted.length === 0) {
		return NextResponse.json({ error: "An alias already uses this address" }, { status: 409 });
	}

	try {
		await ensureEmailRoutingRuleToWorker(env, domain.zoneId, `${localPart}@${domain.hostname}`);
	} catch (error) {
		console.error("ensureEmailRoutingRuleToWorker", error);
		await db.delete(mailboxAliases).where(eq(mailboxAliases.id, aliasId));
		return NextResponse.json(
			{ error: "Failed to create the Cloudflare Email Routing rule for this alias. Please try again." },
			{ status: 502 },
		);
	}

	const aliases = await listMailboxAliases(db, id);
	return NextResponse.json({ aliases });
}

export async function removeAlias(env: CloudflareEnv, user: AdminActor, id: string, aliasId: string | null) {
	if (!aliasId) return NextResponse.json({ error: "Alias is required" }, { status: 400 });

	const db = getDb(env);
	const mailbox = await getManagedMailbox(env, user, id);
	if (!mailbox) return NextResponse.json({ error: "Mailbox not found" }, { status: 404 });

	const [alias] = await db
		.select({
			id: mailboxAliases.id,
			domainId: mailboxAliases.domainId,
			localPart: mailboxAliases.localPart,
			hostname: domains.hostname,
			zoneId: domains.zoneId,
		})
		.from(mailboxAliases)
		.innerJoin(domains, eq(mailboxAliases.domainId, domains.id))
		.where(and(eq(mailboxAliases.id, aliasId), eq(mailboxAliases.mailboxId, id)))
		.limit(1);
	if (!alias) return NextResponse.json({ error: "Alias not found" }, { status: 404 });

	// Keep the Cloudflare rule when the address still resolves through a
	// use-all-domains mailbox or another mailbox's alias on the same address.
	const [domainAliasMailbox] = await db
		.select({ id: mailboxes.id })
		.from(mailboxes)
		.where(and(
			eq(mailboxes.localPart, alias.localPart),
			eq(mailboxes.useAllDomains, true),
			eq(mailboxes.disabled, false),
			ne(mailboxes.id, id),
		))
		.limit(1);

	if (!domainAliasMailbox) {
		try {
			await deleteEmailRoutingRuleForAddress(env, alias.zoneId, `${alias.localPart}@${alias.hostname}`);
		} catch (error) {
			console.error("deleteEmailRoutingRuleForAddress", error);
			return NextResponse.json(
				{ error: "Failed to remove the Cloudflare Email Routing rule for this alias. Please try again." },
				{ status: 502 },
			);
		}
	}

	await db.delete(mailboxAliases).where(eq(mailboxAliases.id, aliasId));
	const aliases = await listMailboxAliases(db, id);
	return NextResponse.json({ aliases });
}
