import { and, asc, eq, isNull, ne } from "drizzle-orm";
import { NextResponse } from "next/server";
import { z, ZodError } from "zod";
import { getDb } from "@/db";
import { calendarEvents, contacts, users } from "@/db/schema";
import { getAvatarImageResponse } from "@/lib/avatar-images";
import { parseUndoSendSeconds } from "@/lib/compose/compose-utils";
import { ComposePreferencesUnavailableError, getComposePreferences, updateComposePreferences } from "@/lib/compose/preferences";
import type { ComposePreferences } from "@/lib/compose/types";
import { getContactId } from "@/lib/contacts/utils";
import { CLOUD_ATTACHMENT_THRESHOLD_BYTES, getOutboundAttachmentMaxMb } from "@/lib/email/attachment-policy";
import { normalizeTrashRetentionDays } from "@/lib/email/trash-retention-utils";
import { getLicenseEntitlements } from "@/lib/licenses/service";
import { syncPersonalIdentity } from "@/lib/profile/sync";
import { isValidTimeZone, normalizeTimeZone, getRequestTimeZone } from "@/lib/time/utils";
import {
	trustRemoteContentSenderSchema,
	updateForwardingEmailSchema,
	updateProfileSchema,
	updateRecipientAddressSettingsSchema,
	updateRemoteContentSettingsSchema,
	updateShortcutsSettingsSchema,
	updateSpamSettingsSchema,
	updateTrashRetentionSettingsSchema,
} from "@/lib/validators";

/**
 * The account-level settings handlers behind both the web session routes (`/api/settings/*`) and the
 * native app routes (`/api/v1/settings/*`). The routes authenticate and pass the user in; everything
 * after that is shared, so the two cannot drift apart.
 */
export type SettingsUser = typeof users.$inferSelect;

const invalidRequest = (error: unknown) =>
	NextResponse.json({ error: error instanceof ZodError ? error.flatten() : "Invalid request" }, { status: 400 });

const readJson = (request: Request) => request.json().catch(() => null);

export async function getProfile(env: CloudflareEnv, user: SettingsUser) {
	const canForwardEmail = (await getLicenseEntitlements(env)).canForwardEmail;
	return NextResponse.json({
		user: {
			id: user.id,
			email: user.email,
			name: user.name,
			resetEmail: user.resetEmail,
			forwardingEmail: user.forwardingEmail,
			canForwardEmail,
			hasAvatar: !!user.avatarKey,
		},
	});
}

export async function updateProfile(env: CloudflareEnv, user: SettingsUser, request: Request) {
	const input = updateProfileSchema.safeParse(await readJson(request));
	if (!input.success) return invalidRequest(input.error);
	const parsed = input.data;

	const db = getDb(env);
	const canForwardEmail = (await getLicenseEntitlements(env)).canForwardEmail;
	if (!canForwardEmail && parsed.forwardingEmail && parsed.forwardingEmail !== user.forwardingEmail) {
		return NextResponse.json({ error: "A Pro or Team license is required for email forwarding" }, { status: 403 });
	}
	const forwardingEmail = parsed.forwardingEmail === undefined ? user.forwardingEmail : parsed.forwardingEmail;
	await syncPersonalIdentity(db, {
		userId: user.id,
		name: parsed.name,
		avatarKey: user.avatarKey,
	});
	await db
		.update(users)
		.set({ resetEmail: parsed.resetEmail, forwardingEmail })
		.where(eq(users.id, user.id));

	return NextResponse.json({
		user: {
			id: user.id,
			email: user.email,
			name: parsed.name,
			resetEmail: parsed.resetEmail,
			forwardingEmail,
			canForwardEmail,
		},
	});
}

export function getProfileAvatar(env: CloudflareEnv, user: SettingsUser, request: Request) {
	if (!user.avatarKey) return new Response("Not found", { status: 404 });
	return getAvatarImageResponse(request, env.BUCKET, user.avatarKey);
}

const updateTimeZoneSchema = z.object({
	timeZone: z.string().trim().min(1).max(80).refine(isValidTimeZone, "Choose a valid IANA timezone").nullable(),
});

export async function updateTimeZone(env: CloudflareEnv, user: SettingsUser, request: Request) {
	const parsed = updateTimeZoneSchema.safeParse(await readJson(request));
	if (!parsed.success) return NextResponse.json({ error: "Choose a valid timezone" }, { status: 400 });
	const timeZone = parsed.data.timeZone ? normalizeTimeZone(parsed.data.timeZone) : null;
	const db = getDb(env);
	// Legacy series have no recorded timezone. Freeze their current recurrence
	// before changing the account preference, so future instants do not move.
	await db.update(calendarEvents).set({ timeZone: getRequestTimeZone(request, user.timeZone) }).where(and(
		eq(calendarEvents.userId, user.id),
		isNull(calendarEvents.timeZone),
		ne(calendarEvents.repeat, "none"),
	));
	await db.update(users).set({ timeZone }).where(eq(users.id, user.id));
	return NextResponse.json({ timeZone });
}

export async function getCompose(env: CloudflareEnv, user: SettingsUser) {
	return NextResponse.json(await getComposePreferences(env, user.id));
}

export async function updateCompose(env: CloudflareEnv, user: SettingsUser, request: Request) {
	const body = (await readJson(request)) as Record<string, unknown> | null;
	const patch: Partial<ComposePreferences> = {};
	if (body && "trackOpensDefault" in body) {
		if (typeof body.trackOpensDefault !== "boolean") return NextResponse.json({ error: "trackOpensDefault must be a boolean" }, { status: 400 });
		patch.trackOpensDefault = body.trackOpensDefault;
	}
	if (body && "undoSendSeconds" in body) {
		const seconds = parseUndoSendSeconds(body.undoSendSeconds);
		if (seconds === null) return NextResponse.json({ error: "undoSendSeconds must be 0, 5, 10, 15 or 30" }, { status: 400 });
		patch.undoSendSeconds = seconds;
	}
	if (Object.keys(patch).length === 0) return NextResponse.json({ error: "Nothing to update" }, { status: 400 });
	try {
		return NextResponse.json(await updateComposePreferences(env, user.id, patch));
	} catch (error) {
		if (error instanceof ComposePreferencesUnavailableError) {
			return NextResponse.json({ error: error.message, code: "MIGRATION_REQUIRED" }, { status: 409 });
		}
		throw error;
	}
}

export async function updateForwarding(env: CloudflareEnv, user: SettingsUser, request: Request) {
	const input = updateForwardingEmailSchema.safeParse(await readJson(request));
	if (!input.success) return invalidRequest(input.error);

	if (!(await getLicenseEntitlements(env)).canForwardEmail) {
		return NextResponse.json({ error: "A Pro or Team license is required for email forwarding" }, { status: 403 });
	}

	await getDb(env)
		.update(users)
		.set({ forwardingEmail: input.data.forwardingEmail })
		.where(eq(users.id, user.id));

	return NextResponse.json({ forwardingEmail: input.data.forwardingEmail });
}

export const getSpamSettings = (user: SettingsUser) => NextResponse.json({ enabled: user.spamProtectionEnabled });

export async function updateSpamSettings(env: CloudflareEnv, user: SettingsUser, request: Request) {
	const input = updateSpamSettingsSchema.safeParse(await readJson(request));
	if (!input.success) return invalidRequest(input.error);
	await getDb(env).update(users).set({ spamProtectionEnabled: input.data.enabled }).where(eq(users.id, user.id));
	return NextResponse.json({ enabled: input.data.enabled });
}

export const getTrashRetention = (user: SettingsUser) => NextResponse.json({ days: normalizeTrashRetentionDays(user.trashRetentionDays) });

export async function updateTrashRetention(env: CloudflareEnv, user: SettingsUser, request: Request) {
	const input = updateTrashRetentionSettingsSchema.safeParse(await readJson(request));
	if (!input.success) return invalidRequest(input.error);
	await getDb(env).update(users).set({ trashRetentionDays: input.data.days }).where(eq(users.id, user.id));
	return NextResponse.json({ days: input.data.days });
}

export const getRecipientAddresses = (user: SettingsUser) => NextResponse.json({ enabled: user.showFullRecipientAddresses });

export async function updateRecipientAddresses(env: CloudflareEnv, user: SettingsUser, request: Request) {
	const input = updateRecipientAddressSettingsSchema.safeParse(await readJson(request));
	if (!input.success) return invalidRequest(input.error);
	await getDb(env).update(users).set({ showFullRecipientAddresses: input.data.enabled }).where(eq(users.id, user.id));
	return NextResponse.json({ enabled: input.data.enabled });
}

export const getShortcuts = (user: SettingsUser) => NextResponse.json({ enabled: user.keyboardShortcutsEnabled });

export async function updateShortcuts(env: CloudflareEnv, user: SettingsUser, request: Request) {
	const input = updateShortcutsSettingsSchema.safeParse(await readJson(request));
	if (!input.success) return invalidRequest(input.error);
	await getDb(env).update(users).set({ keyboardShortcutsEnabled: input.data.enabled }).where(eq(users.id, user.id));
	return NextResponse.json({ enabled: input.data.enabled });
}

// `?sender=` also reports whether the user has already allowed remote content from that address.
export async function getRemoteContent(env: CloudflareEnv, user: SettingsUser, request: Request) {
	const mode = user.remoteContentMode;
	const params = new URL(request.url).searchParams;
	// `?senders=1` lists the senders whose remote content the user has allowed, for the settings page.
	if (params.get("senders") === "1") {
		const rows = await getDb(env)
			.select({ email: contacts.email })
			.from(contacts)
			.where(and(eq(contacts.userId, user.id), eq(contacts.remoteContentAllowed, true)))
			.orderBy(asc(contacts.email));
		return NextResponse.json({ mode, senders: rows.map((row) => row.email) });
	}
	const sender = params.get("sender")?.trim().toLowerCase();
	if (!sender || mode !== "new_sender") return NextResponse.json({ mode });
	const [contact] = await getDb(env)
		.select({ allowed: contacts.remoteContentAllowed, source: contacts.source })
		.from(contacts)
		.where(and(eq(contacts.userId, user.id), eq(contacts.email, sender)))
		.limit(1);
	// Someone the user has written to or added is not a new sender.
	const known = !!contact && (contact.allowed || contact.source !== "inbound");
	return NextResponse.json({ mode, senderAllowed: known });
}

export async function updateRemoteContent(env: CloudflareEnv, user: SettingsUser, request: Request) {
	const input = updateRemoteContentSettingsSchema.safeParse(await readJson(request));
	if (!input.success) return invalidRequest(input.error);
	await getDb(env).update(users).set({ remoteContentMode: input.data.mode }).where(eq(users.id, user.id));
	return NextResponse.json({ mode: input.data.mode });
}

// Remembers that the user allowed remote content from this sender.
export async function trustRemoteContentSender(env: CloudflareEnv, user: SettingsUser, request: Request) {
	const input = trustRemoteContentSenderSchema.safeParse(await readJson(request));
	if (!input.success) return invalidRequest(input.error);
	const { sender } = input.data;

	await getDb(env)
		.insert(contacts)
		.values({ id: getContactId(user.id, sender), userId: user.id, email: sender, source: "inbound", remoteContentAllowed: true })
		.onConflictDoUpdate({ target: [contacts.userId, contacts.email], set: { remoteContentAllowed: true } });
	return NextResponse.json({ senderAllowed: true });
}

// Forgets that the user allowed remote content from this sender; the next message asks again.
export async function forgetRemoteContentSender(env: CloudflareEnv, user: SettingsUser, request: Request) {
	const input = trustRemoteContentSenderSchema.safeParse(await readJson(request));
	if (!input.success) return invalidRequest(input.error);

	await getDb(env)
		.update(contacts)
		.set({ remoteContentAllowed: false })
		.where(and(eq(contacts.userId, user.id), eq(contacts.email, input.data.sender.trim().toLowerCase())));
	return NextResponse.json({ senderAllowed: false });
}

export async function getAttachmentPolicy(env: CloudflareEnv) {
	return Response.json({ maxMb: await getOutboundAttachmentMaxMb(env), cloudThresholdBytes: CLOUD_ATTACHMENT_THRESHOLD_BYTES }, { headers: { "Cache-Control": "no-store" } });
}
