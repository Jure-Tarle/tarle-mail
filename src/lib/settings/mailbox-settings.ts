import { and, eq } from "drizzle-orm";
import { NextResponse } from "next/server";
import { z } from "zod";
import { getDb } from "@/db";
import { mailboxes, routingRules } from "@/db/schema";
import { getMailboxLimitValues, getMailboxUpdateValues, mailboxLimitsSchema, selectMailboxById } from "@/app/api/mailboxes/[id]/utils";
import { resolveRuleTarget } from "@/app/api/routing-rules/utils";
import { newId } from "@/lib/ids";
import { ensureMailboxDomainRouting } from "@/lib/mailboxes/domain-addresses";
import { getMailboxAccessLevel, listAccessibleMailboxes } from "@/lib/mailboxes/access";
import { readMailboxPreferences, saveMailboxColors, saveMailboxOrder } from "@/lib/mailboxes/order";
import { getMailboxSettingsAccess } from "@/lib/mailboxes/settings-access";
import { isPrimaryMailbox, tracksAccountIdentity } from "@/lib/profile/identity-utils";
import { syncPersonalIdentity } from "@/lib/profile/sync";
import { routingRuleSchema, updateMailboxSchema } from "@/lib/validators";
import type { SettingsUser } from "./user-settings";

/**
 * Per-mailbox settings handlers behind both the web session routes and `/api/v1/settings/mailboxes/*`.
 * `allowed` is the mailbox restriction of a native API key (null for none and for web sessions); a
 * mailbox outside it answers like a mailbox the user cannot reach.
 */
type Allowed = string[] | null;

const mailboxNotFound = () => NextResponse.json({ error: "Mailbox not found" }, { status: 404 });
const ruleNotFound = () => NextResponse.json({ error: "Rule not found" }, { status: 404 });
const outside = (allowed: Allowed, mailboxId: string | null) => !!allowed && (!mailboxId || !allowed.includes(mailboxId));
const readJson = (request: Request) => request.json().catch(() => null);

/** What the native apps may change on a mailbox: no storage or send limits, no domain routing. */
const nativeMailboxSchema = updateMailboxSchema
	.pick({ displayName: true, signature: true, autoReplyEnabled: true, autoReplySubject: true, autoReplyBody: true })
	.strict();

type MailboxRow = NonNullable<Awaited<ReturnType<typeof selectMailboxById>>[number]>;

function mailboxResponse(user: SettingsUser, mailbox: MailboxRow, permission: unknown) {
	const { avatarKey, ownerName, ownerEmail, ownerAvatarKey, ...mailboxDetails } = mailbox;
	const identity = tracksAccountIdentity(mailbox, ownerEmail);
	return NextResponse.json({
		mailbox: {
			...mailboxDetails,
			displayName: identity ? ownerName : mailbox.displayName,
			hasAvatar: identity ? !!ownerAvatarKey : !!avatarKey,
			permission,
			canManageSharing: user.role === "admin" && mailbox.type === "shared" && mailbox.userId === user.id,
			isPrimary: isPrimaryMailbox(mailbox, ownerEmail),
		},
	});
}

export async function getMailboxSettings(env: CloudflareEnv, user: SettingsUser, id: string, allowed: Allowed = null) {
	const db = getDb(env);
	const access = await getMailboxSettingsAccess(env, user, id);
	if (!access?.canRead || outside(allowed, id)) return mailboxNotFound();
	const [mailbox] = await selectMailboxById(db, id);
	if (!mailbox) return mailboxNotFound();
	return mailboxResponse(user, mailbox, access.permission);
}

/** `native` limits the update to name, signature and auto-reply; the web route also takes domain routing and the admin limits. */
export async function updateMailboxSettings(env: CloudflareEnv, user: SettingsUser, id: string, request: Request, options: { native?: boolean; allowed?: Allowed } = {}) {
	const body = await readJson(request);
	const parsed = options.native ? nativeMailboxSchema.safeParse(body) : updateMailboxSchema.safeParse(body);
	const limits = mailboxLimitsSchema.safeParse(options.native ? {} : body);

	if (!parsed.success || !limits.success) {
		return NextResponse.json({ error: (parsed.success ? limits : parsed).error!.flatten() }, { status: 400 });
	}
	const data: z.infer<typeof updateMailboxSchema> = parsed.data;
	const limitValues = getMailboxLimitValues(limits.data);
	if (Object.keys(limitValues).length > 0 && user.role !== "admin") {
		return NextResponse.json({ error: "Forbidden" }, { status: 403 });
	}

	const db = getDb(env);
	const access = await getMailboxSettingsAccess(env, user, id);
	const [existing] = await selectMailboxById(db, id);

	if (!existing || !access?.canManage || outside(options.allowed ?? null, id)) {
		return mailboxNotFound();
	}

	const updateValues = { ...getMailboxUpdateValues(data), ...limitValues };
	// Only the primary mailbox carries the account name; renaming any other
	// mailbox writes to that mailbox alone.
	if (tracksAccountIdentity(existing, existing.ownerEmail) && "displayName" in data) {
		const name = data.displayName?.trim();
		if (!name) {
			return NextResponse.json({ error: "A valid account name is required" }, { status: 400 });
		}
		await syncPersonalIdentity(db, {
			userId: existing.userId,
			name,
			avatarKey: existing.ownerAvatarKey,
		});
		delete updateValues.displayName;
	}
	if (data.useAllDomains === true) {
		try {
			await ensureMailboxDomainRouting(env, db, {
				id: existing.id,
				domainId: existing.domainId,
				localPart: existing.localPart,
				useAllDomains: true,
			});
		} catch (error) {
			console.error("ensureMailboxDomainRouting", error);
			return NextResponse.json(
				{ error: "Failed to configure inbound routing for all domains. Please try saving again." },
				{ status: 502 },
			);
		}
	}
	if (Object.keys(updateValues).length > 0) {
		await db
			.update(mailboxes)
			.set(updateValues)
			.where(eq(mailboxes.id, id));
	}

	const [mailbox] = await selectMailboxById(db, id);
	return mailboxResponse(user, mailbox!, access.permission);
}

export async function listRoutingRules(env: CloudflareEnv, user: SettingsUser, mailboxId: string | null, allowed: Allowed = null) {
	if (!mailboxId) {
		return NextResponse.json({ rules: [] });
	}

	const db = getDb(env);
	const access = await getMailboxAccessLevel(db, user, mailboxId);
	if (!access?.canManage || outside(allowed, mailboxId)) {
		return mailboxNotFound();
	}

	const rows = await db
		.select()
		.from(routingRules)
		.where(and(eq(routingRules.mailboxId, mailboxId), eq(routingRules.scope, "mailbox")));
	return NextResponse.json({ rules: rows });
}

export async function createRoutingRule(env: CloudflareEnv, user: SettingsUser, request: Request, allowed: Allowed = null) {
	const parsed = routingRuleSchema.safeParse(await readJson(request));
	if (!parsed.success) {
		return NextResponse.json({ error: parsed.error.flatten() }, { status: 400 });
	}

	const db = getDb(env);
	const access = await getMailboxAccessLevel(db, user, parsed.data.mailboxId);
	if (!access?.canManage || outside(allowed, parsed.data.mailboxId)) {
		return mailboxNotFound();
	}
	const mailbox = access.mailbox;

	const target = await resolveRuleTarget(db, mailbox.id, parsed.data);
	if ("error" in target) {
		return NextResponse.json({ error: target.error }, { status: target.status });
	}

	const id = newId("rule");
	await db.insert(routingRules).values({
		id,
		userId: user.id,
		domainId: mailbox.domainId,
		scope: "mailbox",
		pattern: parsed.data.matchValue.trim(),
		matchField: parsed.data.matchField,
		matchOperator: parsed.data.matchOperator,
		matchValue: parsed.data.matchValue.trim(),
		action: target.action,
		mailboxId: mailbox.id,
		folderId: target.folderId,
		forwardTo: target.forwardTo,
		keepCopy: target.keepCopy,
		priority: parsed.data.priority,
	});

	return NextResponse.json({ id, ...parsed.data });
}

export async function updateRoutingRule(env: CloudflareEnv, user: SettingsUser, id: string, request: Request, allowed: Allowed = null) {
	const parsed = routingRuleSchema.safeParse(await readJson(request));
	if (!parsed.success) {
		return NextResponse.json({ error: parsed.error.flatten() }, { status: 400 });
	}

	const db = getDb(env);
	const [rule] = await db.select().from(routingRules).where(eq(routingRules.id, id)).limit(1);
	if (rule?.scope !== "mailbox" || !rule.mailboxId || rule.mailboxId !== parsed.data.mailboxId || outside(allowed, rule.mailboxId)) {
		return ruleNotFound();
	}
	const access = await getMailboxAccessLevel(db, user, rule.mailboxId);
	if (!access?.canManage) {
		return ruleNotFound();
	}

	const target = await resolveRuleTarget(db, rule.mailboxId, parsed.data);
	if ("error" in target) {
		return NextResponse.json({ error: target.error }, { status: target.status });
	}

	await db
		.update(routingRules)
		.set({
			pattern: parsed.data.matchValue.trim(),
			matchField: parsed.data.matchField,
			matchOperator: parsed.data.matchOperator,
			matchValue: parsed.data.matchValue.trim(),
			action: target.action,
			folderId: target.folderId,
			forwardTo: target.forwardTo,
			keepCopy: target.keepCopy,
			priority: parsed.data.priority,
		})
		.where(eq(routingRules.id, id));

	return NextResponse.json({ ok: true });
}

export async function deleteRoutingRule(env: CloudflareEnv, user: SettingsUser, id: string, allowed: Allowed = null) {
	const db = getDb(env);
	const [rule] = await db.select().from(routingRules).where(eq(routingRules.id, id)).limit(1);
	if (rule?.scope !== "mailbox" || !rule.mailboxId || outside(allowed, rule.mailboxId)) {
		return ruleNotFound();
	}
	const access = await getMailboxAccessLevel(db, user, rule.mailboxId);
	if (!access?.canManage) {
		return ruleNotFound();
	}

	await db.delete(routingRules).where(eq(routingRules.id, id));

	return NextResponse.json({ ok: true });
}

const orderSchema = z.object({ mailboxIds: z.array(z.string().min(1).max(64)).max(500) });

const colorSchema = z.object({
	mailboxId: z.string().min(1).max(64),
	/** "#rrggbb", or null to go back to the automatic colour. */
	color: z.string().regex(/^#[0-9a-fA-F]{6}$/).nullable(),
});

/** The user's mailbox order and colours. A restricted key sees only its own mailboxes. */
export async function getMailboxPreferences(env: CloudflareEnv, user: SettingsUser, allowed: Allowed = null) {
	const db = getDb(env);
	const preferences = await readMailboxPreferences(db, user.id);
	const keep = (id: string) => !allowed || allowed.includes(id);
	return NextResponse.json({
		mailboxIds: preferences.order.filter(keep),
		colors: Object.fromEntries(Object.entries(preferences.colors).filter(([id]) => keep(id))),
	});
}

/** Saves the order the user wants their mailboxes in. Only mailboxes they can access are kept. */
export async function saveOrder(env: CloudflareEnv, user: SettingsUser, request: Request, allowed: Allowed = null) {
	const parsed = orderSchema.safeParse(await readJson(request));
	if (!parsed.success) return NextResponse.json({ error: parsed.error.flatten() }, { status: 400 });

	const db = getDb(env);
	const accessible = new Set((await listAccessibleMailboxes(db, user)).map((mailbox) => mailbox.id));
	const mailboxIds = [...new Set(parsed.data.mailboxIds)].filter((id) => accessible.has(id) && !outside(allowed, id));
	// A restricted key keeps the saved position of the mailboxes it cannot see.
	const saved = allowed ? [...mailboxIds, ...(await readMailboxPreferences(db, user.id)).order.filter((id) => !allowed.includes(id))] : mailboxIds;
	await saveMailboxOrder(db, user.id, saved);
	return NextResponse.json({ mailboxIds });
}

/** Sets or clears the user's own colour for one mailbox they can access. */
export async function saveColor(env: CloudflareEnv, user: SettingsUser, request: Request, allowed: Allowed = null) {
	const parsed = colorSchema.safeParse(await readJson(request));
	if (!parsed.success) return NextResponse.json({ error: parsed.error.flatten() }, { status: 400 });

	const db = getDb(env);
	const accessible = new Set((await listAccessibleMailboxes(db, user)).map((mailbox) => mailbox.id));
	if (!accessible.has(parsed.data.mailboxId) || outside(allowed, parsed.data.mailboxId)) return mailboxNotFound();

	const { colors } = await readMailboxPreferences(db, user.id);
	// Drop colours of mailboxes the user can no longer reach, so the stored map does not grow forever.
	const next = Object.fromEntries(Object.entries(colors).filter(([id]) => accessible.has(id)));
	if (parsed.data.color) next[parsed.data.mailboxId] = parsed.data.color.toLowerCase();
	else delete next[parsed.data.mailboxId];
	await saveMailboxColors(db, user.id, next);
	return NextResponse.json({ colors: next });
}
