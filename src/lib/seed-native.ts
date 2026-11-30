import { count, getTableColumns, inArray, like, or } from "drizzle-orm";
import type { SQLiteTable } from "drizzle-orm/sqlite-core";
import { getDb } from "@/db";
import {
	domains,
	driveItems,
	driveShares,
	folders,
	mailboxAccess,
	mailboxAliases,
	mailboxes,
	messageAttachments,
	messages,
	mfaRecoveryCodes,
	outboundJobs,
	passkeyCredentials,
	routingRules,
	users,
} from "@/db/schema";
import { PASSWORDLESS_PASSWORD_HASH, hashPassword } from "@/lib/auth/password";
import { normalizeRecoveryCode } from "@/lib/auth/recovery-codes";
import { hashSessionToken } from "@/lib/auth/session";
import { totp } from "@/lib/auth/totp";
import { buildPasskeyRow } from "@/lib/auth/webauthn/credentials";
import { ensureBookingUsername } from "@/lib/booking/username";
import { upsertContactFromAddress } from "@/lib/contacts/service";
import { buildSnippet } from "@/lib/email/parse";
import { DRIVE_PART_BYTES, driveObjectKey } from "@/lib/drive/utils";
import { FOLDER_COLOR_VALUES } from "@/lib/folders/colors";
import { ensureDemoUser, demoCredentials } from "@/lib/seed-utils";
import {
	NATIVE_FIXTURE_PREFIX as P,
	buildBulkMessages,
	buildSharedMessages,
	fixtureAttachment,
} from "@/lib/seed-native-messages";

/** Password of every fixture account that has one. Test-only. */
export const nativeFixturePassword = "native-test-password";
/** Base32 TOTP secret of the second-factor account (160 bits, RFC 6238 defaults). Test-only. */
export const nativeTotpSecret = "NATIVETESTSECRETNATIVETESTSECRET";
/** Unused recovery codes of the second-factor account. Test-only. */
export const nativeRecoveryCodes = ["abcde-23456", "fghjk-78923", "mnpqr-45678"];
/** Link token of the publicly shared Drive file. */
export const nativePublicLinkToken = "nativefixturepubliclinktoken0001";

/** 64 MiB plus 1 MiB: one byte over the multipart part size, so the file needs two parts. */
export const NATIVE_BIG_FILE_BYTES = DRIVE_PART_BYTES + 1024 * 1024;

const mainHost = "native.test";
const routingHost = "routing.test";
const zoneId = "00000000000000000000000000000000";

type MailboxPermissionKey = "read_only" | "send_on_behalf" | "send_as" | "full_access";
const sharedPermissions: MailboxPermissionKey[] = ["read_only", "send_on_behalf", "send_as", "full_access"];

type AccountDefinition = {
	key: string;
	local: string;
	name: string;
	/** What the account is for, repeated in the JSON output and in docs/native-test-fixtures.md. */
	purpose: string;
	role?: "admin" | "user";
	canManageUsers?: boolean;
	canManageDomains?: boolean;
	disabled?: boolean;
	driveEnabled?: boolean;
	totp?: boolean;
	passkeyOnly?: boolean;
};

const accountDefinitions: AccountDefinition[] = [
	{ key: "user", local: "user", name: "Native User", purpose: "Normal user: aliases, shared mailbox grants, 500-message mailbox, templates, snooze, scheduled send" },
	{ key: "delegatedAdmin", local: "delegated-admin", name: "Delegated Admin", purpose: "Admin with canManageUsers but without canManageDomains", role: "admin", canManageUsers: true },
	{ key: "mfa", local: "mfa", name: "Second Factor User", purpose: "TOTP enabled and requireSecondFactor, fixed TOTP secret and recovery codes", totp: true },
	{ key: "passkeyOnly", local: "passkey", name: "Passkey Only User", purpose: "No password (passkey-only sentinel), one stored passkey", passkeyOnly: true },
	{ key: "disabled", local: "disabled", name: "Disabled User", purpose: "Disabled account: sign-in must be refused", disabled: true },
	{ key: "drive", local: "drive", name: "Drive User", purpose: "Drive on: folders, shares, a public link, a file over 64 MiB" },
	{ key: "noDrive", local: "nodrive", name: "No Drive User", purpose: "Drive off: the drive scope must not be granted", driveEnabled: false },
];

const fixtureHostnames = [mainHost, routingHost];

export type NativeFixtureAccount = {
	id: string;
	email: string;
	password: string | null;
	role: "admin" | "user";
	purpose: string;
	mailboxId: string;
};

export type NativeFixtureResult = {
	password: string;
	/** The primary admin of the demo seed, owner of the fixture domains and shared mailboxes. */
	owner: { id: string; email: string; password: string };
	accounts: Record<string, NativeFixtureAccount>;
	totp: { email: string; secret: string; currentCode: string; recoveryCodes: string[] };
	domains: { main: { id: string; hostname: string }; routing: { id: string; hostname: string } };
	sharedMailboxes: { id: string; address: string; permission: MailboxPermissionKey; grantedTo: string }[];
	aliases: { id: string; address: string; mailboxId: string }[];
	bulkMailbox: { id: string; address: string; folders: { id: string; name: string }[] };
	snoozedMessageId: string | null;
	scheduledMessageId: string;
	templates: { id: string; title: string }[];
	drive: {
		ownerId: string;
		bigFileId: string;
		bigFileBytes: number;
		publicLink: { itemId: string; token: string };
		shares: { itemId: string; userId: string; role: "view" | "edit" }[];
	};
	routing: { catchAllRuleId: string; mailboxIds: Record<string, string>; ruleIds: string[] };
	counts: Record<string, number>;
};

function chunk<T>(rows: T[], size: number): T[][] {
	return Array.from({ length: Math.ceil(rows.length / size) }, (_, index) => rows.slice(index * size, (index + 1) * size));
}

/** D1 on workerd binds at most 100 variables per statement. */
const D1_MAX_VARIABLES = 100;

/** Multi-row insert that stays under the D1 variable limit; the column count is an upper bound of the variables per row. */
async function insertRows<T extends SQLiteTable>(db: ReturnType<typeof getDb>, table: T, rows: T["$inferInsert"][]) {
	const columns = Object.keys(getTableColumns(table)).length;
	for (const part of chunk(rows, Math.max(1, Math.floor(D1_MAX_VARIABLES / columns)))) {
		await db.insert(table).values(part).onConflictDoNothing();
	}
}

/** A stream of zero bytes with a known length, which R2 on workerd requires (a plain ReadableStream is rejected there). */
function zeroStream(bytes: number): ReadableStream<Uint8Array> {
	let remaining = bytes;
	const source = new ReadableStream<Uint8Array>({
		pull(controller) {
			if (remaining <= 0) return controller.close();
			const size = Math.min(remaining, 1024 * 1024);
			controller.enqueue(new Uint8Array(size));
			remaining -= size;
		},
	});
	const FixedLengthStreamCtor = (globalThis as { FixedLengthStream?: new (length: number) => TransformStream<Uint8Array, Uint8Array> }).FixedLengthStream;
	if (!FixedLengthStreamCtor) return source;
	const fixed = new FixedLengthStreamCtor(bytes);
	void source.pipeTo(fixed.writable);
	return fixed.readable;
}

/** Writes the large Drive file as two streamed multipart parts, so it never sits in memory. Skipped when it is already stored. */
async function ensureBigFile(env: CloudflareEnv, key: string) {
	const existing = await env.BUCKET.head(key);
	if (existing?.size === NATIVE_BIG_FILE_BYTES) return;
	const upload = await env.BUCKET.createMultipartUpload(key, { httpMetadata: { contentType: "application/octet-stream" } });
	try {
		const first = await upload.uploadPart(1, zeroStream(DRIVE_PART_BYTES));
		const second = await upload.uploadPart(2, zeroStream(NATIVE_BIG_FILE_BYTES - DRIVE_PART_BYTES));
		await upload.complete([first, second]);
	} catch (error) {
		await upload.abort().catch(() => undefined);
		throw error;
	}
}

/**
 * Removes everything the fixture seed created, and nothing else: rows by their `nfx-` id prefix, the
 * fixture accounts by id or email, the fixture domains by hostname, and the stored files they pointed at.
 * The demo admin stays.
 */
export async function resetNativeFixtures(env: CloudflareEnv): Promise<void> {
	const db = getDb(env);
	const emails = accountDefinitions.map((account) => `${account.local}@${mainHost}`);
	const keys = [
		...(await db.select({ key: messageAttachments.r2Key }).from(messageAttachments).where(like(messageAttachments.id, `${P}%`))).map((row) => row.key),
		...(await db.select({ key: driveItems.r2Key }).from(driveItems).where(like(driveItems.id, `${P}%`))).flatMap((row) => (row.key ? [row.key] : [])),
	];
	await db.delete(outboundJobs).where(like(outboundJobs.id, `${P}%`));
	await db.delete(messages).where(like(messages.id, `${P}%`));
	await db.delete(driveItems).where(like(driveItems.id, `${P}%`));
	// Mark the accounts deleted first so the last-passkey trigger permits the hard delete (same as /api/seed).
	const fixtureUsers = or(like(users.id, `${P}%`), inArray(users.email, emails));
	await db.update(users).set({ deletedAt: new Date() }).where(fixtureUsers);
	await db.delete(users).where(fixtureUsers);
	await db.delete(domains).where(inArray(domains.hostname, fixtureHostnames));
	if (keys.length > 0) await env.BUCKET.delete(keys);
}

/**
 * Dev-only fixtures for the native apps' contract and end-to-end tests. Extends the demo seed: the demo
 * admin becomes the owner of two fixture domains. Every row has a fixed `nfx-` id and is written with
 * insert-or-skip (accounts: insert-or-restore), so running it again leaves the same state; `resetNativeFixtures`
 * first gives a clean slate. See docs/native-test-fixtures.md.
 */
export async function seedNativeFixtures(env: CloudflareEnv): Promise<NativeFixtureResult> {
	const db = getDb(env);
	const now = Date.now();
	const owner = await ensureDemoUser(env);
	const passwordHash = hashPassword(nativeFixturePassword);

	// Accounts
	const accountIds: Record<string, string> = {};
	for (const account of accountDefinitions) {
		const id = `${P}usr-${account.key}`;
		accountIds[account.key] = id;
		const email = `${account.local}@${mainHost}`;
		const fields = {
			email,
			name: account.name,
			passwordHash: account.passkeyOnly ? PASSWORDLESS_PASSWORD_HASH : passwordHash,
			role: account.role ?? "user",
			isPrimaryAdmin: false,
			canManageUsers: account.canManageUsers ?? false,
			canManageDomains: account.canManageDomains ?? false,
			disabled: account.disabled ?? false,
			driveEnabled: account.driveEnabled ?? true,
			remoteContentMode: "allow" as const,
			totpSecret: account.totp ? nativeTotpSecret : null,
			totpEnabled: account.totp ?? false,
			totpConfirmedAt: account.totp ? new Date(now) : null,
			requireSecondFactor: account.totp ?? false,
			createdByUserId: owner.id,
		};
		await db.insert(users).values({ id, ...fields }).onConflictDoUpdate({ target: users.id, set: fields });
		await ensureBookingUsername(env, id, email);
	}
	await db
		.insert(mfaRecoveryCodes)
		.values(await Promise.all(nativeRecoveryCodes.map(async (code, index) => ({ id: `${P}rc-${index + 1}`, userId: accountIds.mfa, codeHash: await hashSessionToken(normalizeRecoveryCode(code)) }))))
		// A rerun makes a code that a test used valid again.
		.onConflictDoUpdate({ target: mfaRecoveryCodes.id, set: { usedAt: null } });
	await db
		.insert(passkeyCredentials)
		.values({
			...(await buildPasskeyRow(env, { userId: accountIds.passkeyOnly, credentialId: "bmF0aXZlLWZpeHR1cmUtcGFzc2tleQ", publicKey: new Uint8Array(32).fill(7), counter: 0, deviceType: "multiDevice", backedUp: true, name: "Fixture passkey" })),
			id: `${P}pk-1`,
		})
		.onConflictDoNothing();

	// Domains
	const domainRows = [
		{ id: `${P}dom-main`, hostname: mainHost },
		{ id: `${P}dom-routing`, hostname: routingHost },
	];
	for (const domain of domainRows) {
		await db
			.insert(domains)
			.values({ ...domain, userId: owner.id, zoneId, status: "active", routingEnabled: true, sendingRequested: true, sendingProvider: "cloudflare", sendingEnabled: true })
			.onConflictDoNothing();
	}
	const [mainDomain, routingDomain] = domainRows;

	// Mailboxes: one personal mailbox per account, four shared ones, two on the routing domain.
	const mailboxRows: (typeof mailboxes.$inferInsert)[] = [
		...accountDefinitions.map((account) => ({ id: `${P}mbx-${account.key}`, userId: accountIds[account.key], domainId: mainDomain.id, localPart: account.local, displayName: account.name })),
		...sharedPermissions.map((permission) => ({ id: `${P}mbx-shared-${permission}`, userId: owner.id, domainId: mainDomain.id, localPart: `shared-${permission.replace(/_/g, "-")}`, displayName: `Shared (${permission})`, type: "shared" as const })),
		{ id: `${P}mbx-catchall`, userId: owner.id, domainId: routingDomain.id, localPart: "catchall", displayName: "Catch-all" },
		{ id: `${P}mbx-sales`, userId: owner.id, domainId: routingDomain.id, localPart: "sales", displayName: "Sales" },
	];
	await insertRows(db, mailboxes, mailboxRows);
	const addressOf = (id: string) => {
		const row = mailboxRows.find((mailbox) => mailbox.id === id)!;
		return `${row.localPart}@${row.domainId === mainDomain.id ? mainHost : routingHost}`;
	};

	// The normal user holds each permission level on a different shared mailbox.
	const sharedMailboxes = sharedPermissions.map((permission) => {
		const id = `${P}mbx-shared-${permission}`;
		return { id, address: addressOf(id), permission, grantedTo: accountIds.user };
	});
	for (const shared of sharedMailboxes) {
		await db
			.insert(mailboxAccess)
			.values({ id: `${P}mac-${shared.permission}`, mailboxId: shared.id, userId: accountIds.user, permission: shared.permission, createdByUserId: owner.id })
			.onConflictDoUpdate({ target: [mailboxAccess.mailboxId, mailboxAccess.userId], set: { permission: shared.permission } });
	}

	// Aliases: one on the same domain, one on the routing domain, one on a shared mailbox.
	const aliasRows = [
		{ id: `${P}als-user-same`, mailboxId: `${P}mbx-user`, domainId: mainDomain.id, localPart: "user.alias", host: mainHost },
		{ id: `${P}als-user-cross`, mailboxId: `${P}mbx-user`, domainId: routingDomain.id, localPart: "hello", host: routingHost },
		{ id: `${P}als-shared`, mailboxId: `${P}mbx-shared-full_access`, domainId: mainDomain.id, localPart: "team", host: mainHost },
	];
	await insertRows(db, mailboxAliases, aliasRows.map(({ id, mailboxId, domainId, localPart }) => ({ id, mailboxId, domainId, localPart })));

	// Folders of the bulk mailbox. The web app keeps folders flat, so the hierarchy is carried in the names.
	const userMailboxId = `${P}mbx-user`;
	const userAddress = addressOf(userMailboxId);
	const folderNames = ["Projects", "Projects/Alpha", "Projects/Beta", "Receipts", "Receipts/2026", "Travel"];
	const folderRows = folderNames.map((name, index) => ({ id: `${P}fld-${index + 1}`, userId: accountIds.user, mailboxId: userMailboxId, name, color: FOLDER_COLOR_VALUES[index % FOLDER_COLOR_VALUES.length] }));
	await insertRows(db, folders, folderRows);

	// Messages
	const bulk = buildBulkMessages({ now, userId: accountIds.user, mailboxId: userMailboxId, address: userAddress, folderIds: folderRows.map((folder) => folder.id) });
	const scheduledId = `${P}scheduled-1`;
	const scheduledText = "This message is held for scheduled delivery.";
	const templateRows: (typeof messages.$inferInsert)[] = [
		{ title: "Meeting follow-up", text: "Hi,\n\nThanks for your time today. Here are the next steps we agreed on.\n\nBest regards", html: null },
		{ title: "Out of office", text: "Thanks for your message. I am away until Monday and will reply when I am back.", html: "<p>Thanks for your message. I am <b>away until Monday</b> and will reply when I am back.</p>" },
	].map((template, index) => ({
		id: `${P}tpl-${index + 1}`,
		userId: accountIds.user,
		mailboxId: userMailboxId,
		direction: "outbound" as const,
		fromAddr: userAddress,
		toAddr: "",
		subject: template.title,
		snippet: buildSnippet(template.text, template.html),
		textBody: template.text,
		htmlBody: template.html,
		status: "template",
		read: true,
	}));
	const scheduledRow: typeof messages.$inferInsert = {
		id: scheduledId,
		userId: accountIds.user,
		mailboxId: userMailboxId,
		direction: "outbound",
		fromAddr: userAddress,
		toAddr: `"Maya Chen" <maya@acme.test>`,
		subject: "Scheduled: quarterly numbers",
		snippet: buildSnippet(scheduledText, null),
		textBody: scheduledText,
		status: "queued",
		read: true,
	};
	const sharedRows = sharedMailboxes.flatMap((shared) => buildSharedMessages({ now, ownerId: owner.id, key: shared.permission, mailboxId: shared.id, address: shared.address }));
	await insertRows(db, messages, [...bulk.rows, scheduledRow, ...templateRows, ...sharedRows]);
	await db
		.insert(outboundJobs)
		.values({
			id: `${P}job-scheduled-1`,
			userId: accountIds.user,
			messageId: scheduledId,
			status: "queued",
			payload: JSON.stringify({ from: userAddress, to: ["maya@acme.test"], subject: scheduledRow.subject, text: scheduledText, mailboxId: userMailboxId }),
			scheduledAt: new Date(now + 3 * 86_400_000),
		})
		.onConflictDoNothing();
	await insertRows(db, messageAttachments, bulk.attachments.map((attachment) => attachment.row));
	for (const attachment of bulk.attachments) {
		await env.BUCKET.put(attachment.row.r2Key, attachment.content, { httpMetadata: { contentType: attachment.row.contentType } });
	}
	for (const address of bulk.correspondents) {
		await upsertContactFromAddress(env, { userId: accountIds.user, address, source: "inbound" });
	}

	// Drive
	const driveOwner = accountIds.drive;
	const driveItem = (id: string, name: string, parentId: string | null, file?: { size: number; contentType: string; linkToken?: string; trashed?: boolean }) => ({
		id: `${P}drv-${id}`,
		ownerId: driveOwner,
		parentId: parentId ? `${P}drv-${parentId}` : null,
		kind: file ? ("file" as const) : ("folder" as const),
		name,
		r2Key: file ? driveObjectKey(driveOwner, `${P}drv-${id}`) : null,
		size: file?.size ?? 0,
		contentType: file?.contentType ?? "application/x-directory",
		linkToken: file?.linkToken ?? null,
		trashedAt: file?.trashed ? new Date(now) : null,
	});
	const readme = "Fixture file for the native Drive tests.\n";
	const driveRows = [
		driveItem("docs", "Documents", null),
		driveItem("reports", "Reports", "docs"),
		driveItem("photos", "Photos", null),
		driveItem("shared-view", "Shared with user (view)", null),
		driveItem("shared-edit", "Shared with delegated admin (edit)", null),
		driveItem("readme", "readme.txt", "docs", { size: readme.length, contentType: "text/plain" }),
		driveItem("report", "report.pdf", "reports", { size: fixtureAttachment("report.pdf").byteLength, contentType: "application/pdf" }),
		driveItem("shared-file", "shared-note.txt", "shared-view", { size: readme.length, contentType: "text/plain" }),
		driveItem("public", "public-note.txt", null, { size: readme.length, contentType: "text/plain", linkToken: nativePublicLinkToken }),
		driveItem("trashed", "trashed.txt", null, { size: readme.length, contentType: "text/plain", trashed: true }),
		driveItem("big", "big-file.bin", "docs", { size: NATIVE_BIG_FILE_BYTES, contentType: "application/octet-stream" }),
	];
	await insertRows(db, driveItems, driveRows);
	const driveShareRows = [
		{ id: `${P}dsh-view`, itemId: `${P}drv-shared-view`, userId: accountIds.user, role: "view" as const },
		{ id: `${P}dsh-edit`, itemId: `${P}drv-shared-edit`, userId: accountIds.delegatedAdmin, role: "edit" as const },
	];
	await insertRows(db, driveShares, driveShareRows);
	for (const row of driveRows) {
		if (row.kind !== "file" || row.id === `${P}drv-big`) continue;
		const content = row.id === `${P}drv-report` ? fixtureAttachment("report.pdf") : new TextEncoder().encode(readme);
		await env.BUCKET.put(row.r2Key!, content, { httpMetadata: { contentType: row.contentType } });
	}
	await ensureBigFile(env, driveObjectKey(driveOwner, `${P}drv-big`));

	// Domain routing rules of the routing domain, ending in the catch-all.
	const ruleRows: (typeof routingRules.$inferInsert)[] = [
		{ id: `${P}rule-block`, name: "Block a sender", matchField: "sender", matchOperator: "contains", matchValue: "blocked.test", action: "reject", rejectReason: "Sender blocked by fixture rule", priority: 100 },
		{ id: `${P}rule-forward`, name: "Forward forward-* with a copy", matchField: "recipient", matchOperator: "starts_with", matchValue: "forward-", action: "forward", forwardTo: "forward-target@elsewhere.test", keepCopy: true, mailboxId: `${P}mbx-catchall`, priority: 50 },
		{ id: `${P}rule-sales`, name: "Sales mail", matchField: "recipient", matchOperator: "starts_with", matchValue: "sales-", action: "store", mailboxId: `${P}mbx-sales`, priority: 10 },
		{ id: `${P}rule-catchall`, name: "Catch-all", matchField: "recipient", matchOperator: "contains", matchValue: "*", action: "store", mailboxId: `${P}mbx-catchall`, priority: 0 },
	].map((rule) => ({ ...rule, userId: owner.id, domainId: routingDomain.id, scope: "domain" as const, pattern: rule.matchValue }) as typeof routingRules.$inferInsert);
	await insertRows(db, routingRules, ruleRows);

	const counts = await countFixtures(env);
	const accounts = Object.fromEntries(
		accountDefinitions.map((account) => [
			account.key,
			{
				id: accountIds[account.key],
				email: `${account.local}@${mainHost}`,
				password: account.passkeyOnly ? null : nativeFixturePassword,
				role: account.role ?? "user",
				purpose: account.purpose,
				mailboxId: `${P}mbx-${account.key}`,
			},
		]),
	) as Record<string, NativeFixtureAccount>;
	const snoozed = bulk.rows.find((row) => row.snoozedUntil);

	return {
		password: nativeFixturePassword,
		owner: { id: owner.id, email: demoCredentials.email, password: demoCredentials.password },
		accounts,
		totp: { email: accounts.mfa.email, secret: nativeTotpSecret, currentCode: await totp(nativeTotpSecret), recoveryCodes: nativeRecoveryCodes },
		domains: { main: mainDomain, routing: routingDomain },
		sharedMailboxes,
		aliases: aliasRows.map((alias) => ({ id: alias.id, address: `${alias.localPart}@${alias.host}`, mailboxId: alias.mailboxId })),
		bulkMailbox: { id: userMailboxId, address: userAddress, folders: folderRows.map(({ id, name }) => ({ id, name })) },
		snoozedMessageId: snoozed?.id ?? null,
		scheduledMessageId: scheduledId,
		templates: templateRows.map((template) => ({ id: template.id!, title: template.subject! })),
		drive: {
			ownerId: driveOwner,
			bigFileId: `${P}drv-big`,
			bigFileBytes: NATIVE_BIG_FILE_BYTES,
			publicLink: { itemId: `${P}drv-public`, token: nativePublicLinkToken },
			shares: driveShareRows.map(({ itemId, userId, role }) => ({ itemId, userId, role })),
		},
		routing: { catchAllRuleId: `${P}rule-catchall`, mailboxIds: { catchAll: `${P}mbx-catchall`, sales: `${P}mbx-sales` }, ruleIds: ruleRows.map((rule) => rule.id!) },
		counts,
	};
}

/** Row counts of what the fixtures own, so a second run can be compared with the first. */
async function countFixtures(env: CloudflareEnv): Promise<Record<string, number>> {
	const db = getDb(env);
	const tables = { users, mailboxes, mailboxAccess, mailboxAliases, folders, messages, messageAttachments, outboundJobs, driveItems, driveShares, routingRules, mfaRecoveryCodes, passkeyCredentials };
	const entries = await Promise.all(
		Object.entries(tables).map(async ([name, table]) => {
			const [row] = await db.select({ total: count() }).from(table).where(like(table.id, `${P}%`));
			return [name, Number(row.total)] as const;
		}),
	);
	const [bulk] = await db.select({ total: count() }).from(messages).where(like(messages.id, `${P}msg-%`));
	return { ...Object.fromEntries(entries), bulkMessages: Number(bulk.total) };
}
