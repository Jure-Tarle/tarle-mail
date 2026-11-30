import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-native-fixtures-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The seed and its route run for real against an in-memory SQLite database. Only the environment lookup
// is stubbed; the bucket is a recording stub so the 65 MiB Drive file costs no disk.
await build({
	stdin: {
		contents: `
			export { POST as seedRoute } from "./src/app/api/seed/native/route.ts";
			export { seedNativeFixtures, resetNativeFixtures, nativeFixturePassword, nativeTotpSecret, nativeRecoveryCodes, nativePublicLinkToken, NATIVE_BIG_FILE_BYTES } from "./src/lib/seed-native.ts";
			export { verifyTotp } from "./src/lib/auth/totp.ts";
			export { hasPasswordHash, verifyPassword } from "./src/lib/auth/password.ts";
			export { resolveInboundAddress } from "./src/lib/email/routing.ts";
			export { getDb } from "./src/db/index.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "native-fixtures-entry.ts",
	},
	outfile: join(outDir, "entry.mjs"),
	bundle: true,
	platform: "node",
	format: "esm",
	target: "node22",
	tsconfig: join(root, "tsconfig.json"),
	packages: "external",
	alias: { "cloudflare:workers": "./server/runtime/cloudflare-workers.ts" },
	plugins: [
		{
			name: "stubs",
			setup(builder) {
				const stubs = {
					"next/server": "export const NextResponse = { json: (data, init) => Response.json(data, init) };",
					"@/lib/cloudflare": "export function getEnv() { return globalThis.nativeFixturesEnv; }",
				};
				builder.onResolve({ filter: /^(next\/server|@\/lib\/cloudflare)$/ }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({ contents: stubs[args.path], loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const fixtures = await import(pathToFileURL(join(outDir, "entry.mjs")).href);
const { seedRoute, seedNativeFixtures, resetNativeFixtures, nativeFixturePassword, nativeTotpSecret, nativeRecoveryCodes, nativePublicLinkToken, NATIVE_BIG_FILE_BYTES, verifyTotp, hasPasswordHash, verifyPassword, resolveInboundAddress, getDb, SqliteDatabase, applyMigrations } = fixtures;

const MIB = 1024 * 1024;

/** Records sizes only. Streams are read chunk by chunk and dropped, so nothing large is held. */
function createBucket() {
	const objects = new Map();
	const sizeOf = (value) => (typeof value === "string" ? new TextEncoder().encode(value).byteLength : value.byteLength);
	return {
		objects,
		async put(key, value, options) {
			objects.set(key, { size: sizeOf(value), contentType: options?.httpMetadata?.contentType });
		},
		async head(key) {
			return objects.get(key) ?? null;
		},
		async delete(keys) {
			for (const key of Array.isArray(keys) ? keys : [keys]) objects.delete(key);
		},
		async createMultipartUpload(key, options) {
			const parts = new Map();
			return {
				key,
				uploadId: "stub-upload",
				async uploadPart(partNumber, stream) {
					let size = 0;
					const reader = stream.getReader();
					for (let chunk = await reader.read(); !chunk.done; chunk = await reader.read()) size += chunk.value.byteLength;
					parts.set(partNumber, size);
					return { partNumber, etag: `etag-${partNumber}` };
				},
				async complete(done) {
					objects.set(key, { size: done.reduce((total, part) => total + parts.get(part.partNumber), 0), contentType: options?.httpMetadata?.contentType, parts: done.length });
				},
				async abort() {},
			};
		},
	};
}

async function createFixture(t) {
	const database = new SqliteDatabase(":memory:");
	const env = { DB: database, BUCKET: createBucket() };
	t.after(() => {
		database.db.close();
		delete globalThis.nativeFixturesEnv;
	});
	await applyMigrations(database, join(root, "drizzle/migrations"));
	globalThis.nativeFixturesEnv = env;
	return { database, env, sql: (query, ...args) => database.db.prepare(query)[/^\s*select/i.test(query) ? "all" : "run"](...args) };
}

const callRoute = (query = "") => seedRoute(new Request(`http://localhost:3000/api/seed/native${query}`, { method: "POST" }));

test("seeds every account kind with the documented flags and credentials", async (t) => {
	const { env, sql } = await createFixture(t);
	const result = await seedNativeFixtures(env);
	const byEmail = (email) => sql("SELECT * FROM users WHERE email = ?", email)[0];

	const user = byEmail("user@native.test");
	assert.equal(user.role, "user");
	assert.equal(user.is_primary_admin, 0);
	assert.ok(verifyPassword(nativeFixturePassword, user.password_hash));

	const admin = byEmail("delegated-admin@native.test");
	assert.equal(admin.role, "admin");
	assert.equal(admin.can_manage_users, 1);
	assert.equal(admin.can_manage_domains, 0);
	assert.equal(admin.is_primary_admin, 0);

	const mfa = byEmail("mfa@native.test");
	assert.equal(mfa.totp_enabled, 1);
	assert.equal(mfa.require_second_factor, 1);
	assert.equal(mfa.totp_secret, nativeTotpSecret);
	assert.equal(result.totp.secret, nativeTotpSecret);
	assert.ok(await verifyTotp(nativeTotpSecret, result.totp.currentCode));
	assert.equal(sql("SELECT * FROM mfa_recovery_codes WHERE user_id = ?", mfa.id).length, nativeRecoveryCodes.length);

	const passkey = byEmail("passkey@native.test");
	assert.equal(passkey.password_hash, "!passkey-only");
	assert.equal(hasPasswordHash(passkey.password_hash), false);
	assert.equal(passkey.passkey_count, 1);
	assert.equal(result.accounts.passkeyOnly.password, null);

	assert.equal(byEmail("disabled@native.test").disabled, 1);
	assert.equal(byEmail("drive@native.test").drive_enabled, 1);
	assert.equal(byEmail("nodrive@native.test").drive_enabled, 0);

	assert.equal(byEmail("admin@example.com").is_primary_admin, 1, "the demo admin stays the primary admin");
	assert.equal(result.owner.email, "admin@example.com");
	for (const account of Object.values(result.accounts)) assert.equal(byEmail(account.email).id, account.id);
});

test("the normal user holds each shared-mailbox permission level exactly once", async (t) => {
	const { env, sql } = await createFixture(t);
	const result = await seedNativeFixtures(env);
	const grants = sql(
		"SELECT a.permission, m.type, m.local_part FROM mailbox_access a JOIN mailboxes m ON m.id = a.mailbox_id WHERE a.user_id = ? ORDER BY a.permission",
		result.accounts.user.id,
	);
	assert.deepEqual(grants.map((grant) => grant.permission), ["full_access", "read_only", "send_as", "send_on_behalf"]);
	assert.ok(grants.every((grant) => grant.type === "shared"));
	assert.equal(new Set(grants.map((grant) => grant.local_part)).size, 4);
	assert.deepEqual(result.sharedMailboxes.map((mailbox) => mailbox.permission).sort(), ["full_access", "read_only", "send_as", "send_on_behalf"]);
	// A rerun puts a changed grant back.
	sql("UPDATE mailbox_access SET permission = 'full_access' WHERE user_id = ? AND permission = 'read_only'", result.accounts.user.id);
	await seedNativeFixtures(env);
	assert.deepEqual(sql("SELECT permission FROM mailbox_access WHERE user_id = ? ORDER BY permission", result.accounts.user.id).map((row) => row.permission), ["full_access", "read_only", "send_as", "send_on_behalf"]);
});

test("running twice, and reset then seed, give the same end state", async (t) => {
	const { env, sql } = await createFixture(t);
	const snapshot = () =>
		Object.fromEntries(
			["users", "domains", "mailboxes", "mailbox_access", "mailbox_aliases", "folders", "messages", "message_attachments", "outbound_jobs", "contacts", "drive_items", "drive_shares", "routing_rules", "mfa_recovery_codes", "passkey_credentials"].map((table) => [table, sql(`SELECT count(*) AS total FROM ${table}`)[0].total]),
		);
	const first = await seedNativeFixtures(env);
	const afterFirst = snapshot();
	const objectsAfterFirst = env.BUCKET.objects.size;
	const second = await seedNativeFixtures(env);
	assert.deepEqual(snapshot(), afterFirst);
	assert.deepEqual(second.counts, first.counts);
	assert.equal(env.BUCKET.objects.size, objectsAfterFirst);
	assert.deepEqual({ ...second, totp: undefined }, { ...first, totp: undefined });

	await resetNativeFixtures(env);
	assert.equal(sql("SELECT count(*) AS total FROM users WHERE email LIKE '%@native.test'")[0].total, 0);
	assert.equal(sql("SELECT count(*) AS total FROM messages WHERE id LIKE 'nfx-%'")[0].total, 0);
	assert.equal(sql("SELECT count(*) AS total FROM domains WHERE hostname IN ('native.test', 'routing.test')")[0].total, 0);
	assert.equal(env.BUCKET.objects.size, 0);
	assert.equal(sql("SELECT count(*) AS total FROM users WHERE email = 'admin@example.com'")[0].total, 1, "reset keeps the demo admin");

	const third = await seedNativeFixtures(env);
	assert.deepEqual(third.counts, first.counts);
	assert.deepEqual(snapshot(), afterFirst);
});

test("no statement binds more variables than workerd D1 allows", async (t) => {
	const { database, env } = await createFixture(t);
	let widest = 0;
	const prepare = database.prepare.bind(database);
	env.DB = Object.assign(Object.create(database), {
		prepare(query) {
			const statement = prepare(query);
			const bind = statement.bind.bind(statement);
			statement.bind = (...values) => {
				widest = Math.max(widest, values.length);
				assert.ok(values.length <= 100, `${values.length} variables in: ${query.slice(0, 80)}`);
				return bind(...values);
			};
			return statement;
		},
	});
	await seedNativeFixtures(env);
	assert.ok(widest > 0 && widest <= 100, `widest statement binds ${widest}`);
});

test("the bulk mailbox has 500 varied messages in nested folders", async (t) => {
	const { env, sql } = await createFixture(t);
	const result = await seedNativeFixtures(env);
	const mailboxId = result.bulkMailbox.id;
	const bulk = sql("SELECT * FROM messages WHERE mailbox_id = ? AND id LIKE 'nfx-msg-%'", mailboxId);
	assert.equal(bulk.length, 500);
	assert.equal(result.counts.bulkMessages, 500);

	assert.ok(bulk.some((message) => message.starred === 1));
	assert.ok(bulk.some((message) => message.direction === "inbound" && message.read === 0));
	assert.ok(bulk.some((message) => message.html_body === null && message.text_body));
	assert.ok(bulk.some((message) => message.html_body?.includes("https://images.native.test/")));
	assert.ok(bulk.some((message) => /<img[^>]*width="1" height="1"/.test(message.html_body ?? "")), "a 1x1 tracking pixel");
	assert.ok(bulk.some((message) => message.html_body && !message.html_body.includes("native.test/")), "HTML without remote content");
	for (const status of ["received", "sent", "draft", "spam", "trash"]) assert.ok(bulk.some((message) => message.status === status), status);
	assert.ok(bulk.some((message) => message.folder_id), "mail in custom folders");

	const threads = new Map();
	for (const message of bulk) threads.set(message.thread_id, (threads.get(message.thread_id) ?? 0) + 1);
	const threadSizes = [...threads.values()].filter((size) => size > 1);
	assert.equal(threadSizes.length, 40);
	assert.ok(threadSizes.every((size) => size >= 3 && size <= 5));
	const reply = bulk.find((message) => message.in_reply_to);
	assert.ok(reply.references_header.includes(reply.in_reply_to));

	const attachments = sql("SELECT a.*, m.mailbox_id FROM message_attachments a JOIN messages m ON m.id = a.message_id");
	assert.ok(attachments.length >= 30);
	assert.ok(attachments.every((attachment) => env.BUCKET.objects.get(attachment.r2_key)?.size === attachment.size));
	assert.ok(new Set(attachments.map((attachment) => attachment.content_type)).size >= 3);

	assert.equal(result.bulkMailbox.folders.length, 6);
	assert.ok(result.bulkMailbox.folders.some((folder) => folder.name === "Projects/Alpha"));
	assert.equal(sql("SELECT count(*) AS total FROM folders WHERE mailbox_id = ?", mailboxId)[0].total, 6);
	assert.deepEqual(sql("SELECT a.local_part FROM mailbox_aliases a JOIN mailboxes m ON m.id = a.mailbox_id WHERE m.id = ? ORDER BY a.local_part", mailboxId).map((alias) => alias.local_part), ["hello", "user.alias"]);
});

test("one snoozed message, one scheduled send and two templates", async (t) => {
	const { env, sql } = await createFixture(t);
	const result = await seedNativeFixtures(env);
	const now = Date.now();
	const snoozed = sql("SELECT * FROM messages WHERE snoozed_until IS NOT NULL");
	assert.equal(snoozed.length, 1);
	assert.equal(snoozed[0].id, result.snoozedMessageId);
	assert.ok(snoozed[0].snoozed_until * 1000 > now, "snoozed into the future");

	const scheduled = sql("SELECT j.*, m.status AS message_status FROM outbound_jobs j JOIN messages m ON m.id = j.message_id WHERE j.scheduled_at IS NOT NULL");
	assert.equal(scheduled.length, 1);
	assert.equal(scheduled[0].message_id, result.scheduledMessageId);
	assert.equal(scheduled[0].status, "queued");
	assert.equal(scheduled[0].message_status, "queued");
	assert.ok(scheduled[0].scheduled_at * 1000 > now);

	const templates = sql("SELECT id, subject FROM messages WHERE status = 'template' ORDER BY id");
	assert.deepEqual(templates.map((template) => template.subject), result.templates.map((template) => template.title));
	assert.equal(templates.length, 2);
});

test("the drive user has folders, shares, a public link and a file over 64 MiB", async (t) => {
	const { env, sql } = await createFixture(t);
	const result = await seedNativeFixtures(env);
	const owner = result.accounts.drive.id;
	const items = sql("SELECT * FROM drive_items WHERE owner_id = ?", owner);
	assert.ok(items.filter((item) => item.kind === "folder").length >= 4);
	assert.ok(items.some((item) => item.kind === "folder" && item.parent_id), "a nested folder");
	assert.ok(items.some((item) => item.trashed_at), "a trashed file");

	const big = items.find((item) => item.id === result.drive.bigFileId);
	assert.equal(big.size, NATIVE_BIG_FILE_BYTES);
	assert.ok(big.size > 64 * MIB);
	const stored = env.BUCKET.objects.get(big.r2_key);
	assert.equal(stored.size, big.size);
	assert.equal(stored.parts, 2);
	assert.equal(big.upload_id, null, "a finished file, not an open upload");

	const shares = sql("SELECT * FROM drive_shares ORDER BY role");
	assert.deepEqual(shares.map((share) => share.role), ["edit", "view"]);
	assert.ok(shares.every((share) => share.user_id !== owner));
	assert.equal(sql("SELECT * FROM drive_items WHERE link_token = ?", nativePublicLinkToken).length, 1);
	assert.equal(result.drive.publicLink.token, nativePublicLinkToken);
});

test("the routing domain resolves blocked, forwarded, sales and catch-all addresses", async (t) => {
	const { env, database } = await createFixture(t);
	const result = await seedNativeFixtures(env);
	const resolve = (to, from) => resolveInboundAddress(getDb({ DB: database }), to, from);

	const blocked = await resolve("anyone@routing.test", "spam@blocked.test");
	assert.equal(blocked.action, "reject");
	const forward = await resolve("forward-me@routing.test", "a@acme.test");
	assert.equal(forward.action, "forward");
	assert.equal(forward.forwardTo, "forward-target@elsewhere.test");
	const sales = await resolve("sales-emea@routing.test", "a@acme.test");
	assert.equal(sales.action, "store");
	assert.equal(sales.mailbox.mailboxId, result.routing.mailboxIds.sales);
	const other = await resolve("whatever@routing.test", "a@acme.test");
	assert.equal(other.action, "store");
	assert.equal(other.mailbox.mailboxId, result.routing.mailboxIds.catchAll);
	assert.equal(other.ruleId, result.routing.catchAllRuleId);
	const real = await resolve("hello@routing.test", "a@acme.test");
	assert.equal(real.mailbox.mailboxId, result.accounts.user.mailboxId, "an alias beats the catch-all");
});

test("the route returns every credential as JSON and refuses in production", async (t) => {
	const { env, sql } = await createFixture(t);
	const response = await callRoute("?reset=1");
	assert.equal(response.status, 200);
	const body = await response.json();
	assert.equal(body.ok, true);
	assert.equal(body.password, nativeFixturePassword);
	assert.equal(body.totp.secret, nativeTotpSecret);
	assert.equal(Object.keys(body.accounts).length, 7);
	assert.ok(body.accounts.user.id && body.accounts.user.email && body.accounts.user.mailboxId);
	assert.equal(sql("SELECT count(*) AS total FROM users WHERE email LIKE '%@native.test'")[0].total, 7);
	assert.equal((await callRoute()).status, 200, "a second call without reset is fine");
	assert.deepEqual((await (await callRoute()).json()).counts, body.counts);

	const previous = process.env.NODE_ENV;
	process.env.NODE_ENV = "production";
	try {
		const { database: other, env: untouched } = await createFixture(t);
		const refused = await callRoute();
		assert.equal(refused.status, 403);
		assert.deepEqual(await refused.json(), { error: "Not available in production" });
		assert.equal(other.db.prepare("SELECT count(*) AS total FROM users").get().total, 0, "nothing was written");
		assert.equal(untouched.BUCKET.objects.size, 0);
	} finally {
		process.env.NODE_ENV = previous;
	}
	void env;
});
