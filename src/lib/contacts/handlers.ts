import { and, eq, like } from "drizzle-orm";
import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { contacts, routingRules } from "@/db/schema";
import { getContactByEmail, listContacts, parseContactsLimit, parseSearchLimit, saveManualContact, searchContacts, toContactDetails } from "@/app/api/contacts/utils";
import type { ContactRequestInput } from "@/app/api/contacts/types";
import type { BlockContactRequest } from "@/app/api/contacts/block/types";
import { deleteAvatarImages, getAvatarImageResponse } from "@/lib/avatar-images";
import { blockContact } from "@/lib/contacts/service";
import { importGravatarAvatar } from "@/lib/contacts/gravatar";
import { normalizeEmailAddress } from "@/lib/email/address";
import { getMailboxAccessLevel } from "@/lib/mailboxes/access";
import { getPersonalIdentityForAddress, syncPersonalIdentity } from "@/lib/profile/sync";
import { parseAddress } from "@/lib/utils";
import type { SettingsUser } from "@/lib/settings/user-settings";

/**
 * Contact handlers behind both the web session routes (`/api/contacts/**`) and the native
 * `/api/v1/contacts/**` routes. `allowed` is the mailbox restriction of a native API key (null for
 * none and for web sessions); a mailbox outside it answers like a mailbox the user cannot reach.
 * Contacts belong to the mailbox owner; the mailbox is only how access is decided.
 */
type Allowed = string[] | null;

const mailboxNotFound = () => NextResponse.json({ error: "Mailbox not found" }, { status: 404 });
const outside = (allowed: Allowed, mailboxId: string | null | undefined) => !!allowed && (!mailboxId || !allowed.includes(mailboxId));
const readJson = (request: Request) => request.json().catch(() => null);

export async function getContacts(env: CloudflareEnv, user: SettingsUser, request: Request, allowed: Allowed = null) {
	const url = new URL(request.url);
	const mailboxId = url.searchParams.get("mailboxId");
	const email = normalizeEmailAddress(url.searchParams.get("address") ?? "");
	if (!mailboxId) {
		return NextResponse.json({ error: "Mailbox and contact are required" }, { status: 400 });
	}

	const db = getDb(env);
	const access = await getMailboxAccessLevel(db, user, mailboxId);
	if (!access?.canRead || outside(allowed, mailboxId)) return mailboxNotFound();

	// No address means a listing: the search box on the Contacts page and the
	// composer's suggestions both read this shape.
	if (!email) {
		const rows = await listContacts(db, {
			userId: access.mailbox.userId,
			query: (url.searchParams.get("q") ?? "").trim(),
			limit: parseContactsLimit(url.searchParams.get("limit")),
		});
		return NextResponse.json({
			contacts: rows.map((contact) => toContactDetails(contact)),
		});
	}

	const storedContact = toContactDetails(await getContactByEmail(db, access.mailbox.userId, email));
	const account = await getPersonalIdentityForAddress(db, access.mailbox.userId, email);
	const contact = account
		? {
				...(storedContact ?? {}),
				email,
				displayName: account.name,
				hasAvatar: !!account.avatarKey,
				source: "manual" as const,
				blocked: storedContact?.blocked ?? false,
				lastSeenAt: storedContact?.lastSeenAt ?? null,
			}
		: storedContact;
	return NextResponse.json({
		contact: contact ?? {
			email,
			displayName: null,
			hasAvatar: false,
			source: null,
			blocked: false,
			lastSeenAt: null,
		},
	});
}

/** Recipient autocomplete: prefix matches on address, name or any word of the name, alphabetical. */
export async function searchContactSuggestions(env: CloudflareEnv, user: SettingsUser, request: Request, allowed: Allowed = null) {
	const url = new URL(request.url);
	const mailboxId = url.searchParams.get("mailboxId");
	if (!mailboxId) return NextResponse.json({ error: "Mailbox is required" }, { status: 400 });

	const db = getDb(env);
	const access = await getMailboxAccessLevel(db, user, mailboxId);
	if (!access?.canRead || outside(allowed, mailboxId)) return mailboxNotFound();

	const rows = await searchContacts(db, {
		userId: access.mailbox.userId,
		query: (url.searchParams.get("q") ?? "").trim(),
		limit: parseSearchLimit(url.searchParams.get("limit")),
	});
	return NextResponse.json({ contacts: rows.map((contact) => toContactDetails(contact)) });
}

export async function createContact(env: CloudflareEnv, user: SettingsUser, request: Request, allowed: Allowed = null) {
	const body = (await readJson(request)) as ContactRequestInput | null;
	const email = normalizeEmailAddress(body?.address ?? "");
	const displayName = body?.displayName?.trim() || null;
	if (!body?.mailboxId || !parseAddress(email) || (displayName && displayName.length > 100)) {
		return NextResponse.json({ error: "A valid contact is required" }, { status: 400 });
	}

	const db = getDb(env);
	const access = await getMailboxAccessLevel(db, user, body.mailboxId);
	if (!access?.canManage || outside(allowed, body.mailboxId)) return mailboxNotFound();

	// The address can be one of the user's own accounts; keep its name in step like PATCH does.
	const account = await getPersonalIdentityForAddress(db, access.mailbox.userId, email);
	if (account && account.userId === user.id && displayName) {
		await syncPersonalIdentity(db, {
			userId: account.userId,
			name: displayName,
			avatarKey: account.avatarKey,
		});
	}
	const existing = await getContactByEmail(db, access.mailbox.userId, email);
	const saved = await saveManualContact(db, {
		userId: access.mailbox.userId,
		email,
		displayName,
	});
	if (!existing && saved) {
		const avatarKey = await importGravatarAvatar(env, access.mailbox.userId, email);
		if (avatarKey) {
			await db.update(contacts).set({ avatarKey }).where(eq(contacts.id, saved.id));
			return NextResponse.json({ contact: { ...toContactDetails(saved), hasAvatar: true } });
		}
	}
	return NextResponse.json({ contact: toContactDetails(saved) });
}

export async function updateContact(env: CloudflareEnv, user: SettingsUser, request: Request, allowed: Allowed = null) {
	const body = (await readJson(request)) as ContactRequestInput | null;
	const email = normalizeEmailAddress(body?.address ?? "");
	const displayName = body?.displayName?.trim() ?? "";
	if (!body?.mailboxId || !email || !displayName || displayName.length > 100) {
		return NextResponse.json({ error: "A valid contact name is required" }, { status: 400 });
	}

	const db = getDb(env);
	const access = await getMailboxAccessLevel(db, user, body.mailboxId);
	if (!access?.canManage || outside(allowed, body.mailboxId)) return mailboxNotFound();
	const account = await getPersonalIdentityForAddress(db, access.mailbox.userId, email);
	if (account) {
		if (account.userId !== user.id) {
			return NextResponse.json({ error: "Only the account owner can change this contact" }, { status: 403 });
		}
		await syncPersonalIdentity(db, {
			userId: account.userId,
			name: displayName,
			avatarKey: account.avatarKey,
		});
	}
	const contact = toContactDetails(await saveManualContact(db, {
		userId: access.mailbox.userId,
		email,
		displayName,
	}));
	return NextResponse.json({ contact });
}

export async function deleteContact(env: CloudflareEnv, user: SettingsUser, request: Request, allowed: Allowed = null) {
	const url = new URL(request.url);
	const mailboxId = url.searchParams.get("mailboxId");
	const email = normalizeEmailAddress(url.searchParams.get("address") ?? "");
	if (!mailboxId || !email) {
		return NextResponse.json({ error: "Mailbox and contact are required" }, { status: 400 });
	}

	const db = getDb(env);
	const access = await getMailboxAccessLevel(db, user, mailboxId);
	if (!access?.canManage || outside(allowed, mailboxId)) return mailboxNotFound();

	const existing = await getContactByEmail(db, access.mailbox.userId, email);
	if (existing?.avatarKey) {
		await deleteAvatarImages(env.BUCKET, existing.avatarKey);
	}
	await db
		.delete(contacts)
		.where(and(eq(contacts.userId, access.mailbox.userId), eq(contacts.email, email)));
	return NextResponse.json({ ok: true });
}

export async function blockContactForMailbox(env: CloudflareEnv, user: SettingsUser, request: Request, allowed: Allowed = null) {
	const body = (await readJson(request)) as BlockContactRequest | null;
	if (!body?.mailboxId || !body.address?.trim()) {
		return NextResponse.json({ error: "Mailbox and contact are required" }, { status: 400 });
	}

	const access = await getMailboxAccessLevel(getDb(env), user, body.mailboxId);
	if (!access?.canManage || outside(allowed, body.mailboxId)) return mailboxNotFound();

	const contact = await blockContact(env, {
		userId: access.mailbox.userId,
		mailboxId: access.mailbox.id,
		domainId: access.mailbox.domainId,
		address: body.address,
	});
	return NextResponse.json({ contact });
}

/**
 * Native only (the web has no unblock): removes the block rule `blockContact` made for this mailbox
 * and clears the contact's flag once no block rule for the address is left on any of the owner's mailboxes.
 */
export async function unblockContactForMailbox(env: CloudflareEnv, user: SettingsUser, request: Request, allowed: Allowed = null) {
	const url = new URL(request.url);
	const mailboxId = url.searchParams.get("mailboxId");
	const email = normalizeEmailAddress(url.searchParams.get("address") ?? "");
	if (!mailboxId || !email) {
		return NextResponse.json({ error: "Mailbox and contact are required" }, { status: 400 });
	}

	const db = getDb(env);
	const access = await getMailboxAccessLevel(db, user, mailboxId);
	if (!access?.canManage || outside(allowed, mailboxId)) return mailboxNotFound();

	const userId = access.mailbox.userId;
	await db.delete(routingRules).where(eq(routingRules.id, `block:${mailboxId}:${email}`));
	const [remaining] = await db
		.select({ id: routingRules.id })
		.from(routingRules)
		.where(and(eq(routingRules.userId, userId), like(routingRules.id, "block:%"), eq(routingRules.matchValue, email)))
		.limit(1);
	if (!remaining) {
		await db.update(contacts).set({ blocked: false }).where(and(eq(contacts.userId, userId), eq(contacts.email, email)));
	}
	const contact = toContactDetails(await getContactByEmail(db, userId, email));
	return NextResponse.json({ contact: contact ?? { email, blocked: false } });
}

export async function getContactAvatar(env: CloudflareEnv, user: SettingsUser, request: Request, allowed: Allowed = null) {
	const url = new URL(request.url);
	const mailboxId = url.searchParams.get("mailboxId");
	const email = normalizeEmailAddress(url.searchParams.get("address") ?? "");
	if (!mailboxId || !email) return new Response("Not found", { status: 404 });

	const db = getDb(env);
	const access = await getMailboxAccessLevel(db, user, mailboxId);
	if (!access?.canRead || outside(allowed, mailboxId)) return new Response("Not found", { status: 404 });
	const account = await getPersonalIdentityForAddress(db, access.mailbox.userId, email);
	const [contact] = await db
		.select({ avatarKey: contacts.avatarKey })
		.from(contacts)
		.where(and(eq(contacts.userId, access.mailbox.userId), eq(contacts.email, email)))
		.limit(1);
	const avatarKey = account ? account.avatarKey : contact?.avatarKey;
	// Uploading an avatar changes the URL's version, so a cached miss never hides a new one.
	if (!avatarKey) return new Response("Not found", { status: 404, headers: { "Cache-Control": "private, max-age=600" } });

	return getAvatarImageResponse(request, env.BUCKET, avatarKey);
}
