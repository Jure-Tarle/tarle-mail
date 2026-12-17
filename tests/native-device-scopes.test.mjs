import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-native-device-scopes-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The two routes run for real against an in-memory SQLite database. Only the environment lookup, the
// login rate limit, the activity log and the second-factor check are stubbed.
await build({
	stdin: {
		contents: `
			export { POST as deviceLogin, DELETE as deviceLogout } from "./src/app/api/auth/device/route.ts";
			export { GET as me } from "./src/app/api/v1/me/route.ts";
			export { listDeviceKeys, grantDeviceScopes } from "./src/lib/auth/device-keys.ts";
			export { hashPassword } from "./src/lib/auth/password.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "native-device-scopes-entry.ts",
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
					"@/lib/cloudflare": "export function getEnv() { return globalThis.nativeDeviceScopesEnv; }",
					"@/lib/auth/rate-limit": "export async function allowDeviceLoginAttempt() { return true; } export async function allowDeviceAccountAttempt() { return true; }",
					"@/lib/auth/activity": "export async function recordAuthActivity() {}",
					"@/lib/auth/mfa": "export async function verifySecondFactor(env, user, code) { return code === '123456'; }",
				};
				builder.onResolve({ filter: /^(next\/server|@\/lib\/cloudflare|@\/lib\/auth\/rate-limit|@\/lib\/auth\/activity|@\/lib\/auth\/mfa)$/ }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({ contents: stubs[args.path], loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const { deviceLogin, deviceLogout, me, listDeviceKeys, grantDeviceScopes, hashPassword, clearApiKeyVerificationCache, SqliteDatabase, applyMigrations } = await import(
	pathToFileURL(join(outDir, "entry.mjs")).href
);

const PASSWORD = "correct horse battery";

async function createFixture(t) {
	clearApiKeyVerificationCache();
	const database = new SqliteDatabase(":memory:");
	t.after(() => {
		database.db.close();
		clearApiKeyVerificationCache();
		delete globalThis.nativeDeviceScopesEnv;
	});
	await applyMigrations(database, join(root, "drizzle/migrations"));
	const hash = hashPassword(PASSWORD);
	const insertUser = database.db.prepare("INSERT INTO users (id, email, name, password_hash, role, drive_enabled, is_primary_admin, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, 1)");
	insertUser.run("admin", "admin@one.test", "Admin", hash, "admin", 1, 1);
	insertUser.run("member", "member@one.test", "Member", hash, "user", 1, 0);
	insertUser.run("nodrive", "nodrive@one.test", "No Drive", hash, "user", 0, 0);
	database.db.prepare("INSERT INTO domains (id, user_id, hostname, zone_id, status, created_at) VALUES ('d1', 'admin', 'one.test', 'manual', 'active', 1)").run();
	const insertMailbox = database.db.prepare("INSERT INTO mailboxes (id, user_id, domain_id, local_part, type, created_at) VALUES (?, ?, 'd1', ?, ?, 1)");
	insertMailbox.run("m-main", "member", "member", "personal");
	insertMailbox.run("m-shared", "admin", "team", "shared");
	database.db.prepare("INSERT INTO mailbox_access (id, mailbox_id, user_id, permission, created_at) VALUES ('ma1', 'm-shared', 'member', 'read_only', 1)").run();
	globalThis.nativeDeviceScopesEnv = { DB: database };
	return { database };
}

const post = (body) =>
	deviceLogin(new Request("https://mail.example/api/auth/device", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) }));
const login = (email, scopes, extra = {}) => post({ email, password: PASSWORD, deviceName: "Test phone", ...(scopes === undefined ? {} : { scopes }), ...extra });
const getMe = (key) => me(new Request("https://mail.example/api/v1/me", { headers: key ? { Authorization: `Bearer ${key}` } : {} }));
const storedScopes = (database, keyId) => JSON.parse(database.db.prepare("SELECT scopes FROM api_keys WHERE id = ?").get(keyId).scopes);

test("AC1: no scopes requested gives exactly [jmap]", async (t) => {
	const { database } = await createFixture(t);
	const response = await login("member@one.test");
	assert.equal(response.status, 200);
	const body = await response.json();
	assert.deepEqual(body.scopes, ["jmap"]);
	assert.deepEqual(storedScopes(database, body.keyId), ["jmap"]);
	assert.equal(body.email, "member@one.test");
	assert.deepEqual(grantDeviceScopes(undefined, true), ["jmap"]);
	assert.deepEqual(grantDeviceScopes([], true), ["jmap"]);
});

test("non-admin extras are granted, unknown scopes are ignored", async (t) => {
	const { database } = await createFixture(t);
	const body = await (await login("member@one.test", ["contacts", "settings", "mail:extras", "bogus", "*", "jmap"])).json();
	assert.deepEqual(body.scopes, ["jmap", "mail:extras", "settings", "contacts"]);
	assert.deepEqual(storedScopes(database, body.keyId), body.scopes);
});

test("AC2: admin scopes are never granted, not even to an admin", async (t) => {
	const { database } = await createFixture(t);
	const requested = ["admin:users", "admin:domains", "admin:system", "domains", "accounts", "mailboxes", "storage", "settings"];
	for (const email of ["admin@one.test", "member@one.test"]) {
		const body = await (await login(email, requested)).json();
		assert.deepEqual(body.scopes, ["jmap", "settings"], email);
		assert.deepEqual(storedScopes(database, body.keyId), ["jmap", "settings"], email);
	}
});

test("AC3: drive is granted only when the account has Drive on", async (t) => {
	await createFixture(t);
	assert.deepEqual((await (await login("member@one.test", ["drive"])).json()).scopes, ["jmap", "drive"]);
	assert.deepEqual((await (await login("nodrive@one.test", ["drive", "contacts"])).json()).scopes, ["jmap", "contacts"]);
});

test("a malformed scopes value is a 400", async (t) => {
	await createFixture(t);
	assert.equal((await login("member@one.test", "drive")).status, 400);
	assert.equal((await login("member@one.test", [1])).status, 400);
});

test("the challenge step takes the scopes again and applies the same rules", async (t) => {
	const { database } = await createFixture(t);
	database.db.prepare("UPDATE users SET require_second_factor = 1, totp_enabled = 1, totp_secret = 'secret' WHERE id = 'admin'").run();
	const first = await (await login("admin@one.test", ["settings", "admin:users"])).json();
	assert.equal(first.mfaRequired, true);
	assert.equal(first.key, undefined);
	const wrong = await post({ challengeToken: first.challengeToken, code: "000000", deviceName: "Test phone", scopes: ["settings"] });
	assert.equal(wrong.status, 401);
	// A wrong code ends the challenge (one guess each), so the app starts over with the password.
	const retry = await (await login("admin@one.test", ["settings"])).json();
	const done = await (await post({ challengeToken: retry.challengeToken, code: "123456", deviceName: "Test phone", scopes: ["contacts", "admin:users", "drive"] })).json();
	assert.deepEqual(done.scopes, ["jmap", "contacts", "drive"]);
	assert.deepEqual(storedScopes(database, done.keyId), ["jmap", "contacts", "drive"]);
	const legacy = await (await login("admin@one.test", undefined)).json();
	assert.equal(legacy.mfaRequired, true);
	const bare = await (await post({ challengeToken: legacy.challengeToken, code: "123456", deviceName: "Old client" })).json();
	assert.deepEqual(bare.scopes, ["jmap"]);
});

test("the web device list shows each device's scopes", async (t) => {
	const { database } = await createFixture(t);
	await login("member@one.test");
	await login("member@one.test", ["settings"]);
	const devices = await listDeviceKeys({ DB: database }, "member");
	assert.deepEqual(devices.map((device) => device.scopes).sort(), [["jmap"], ["jmap", "settings"]]);
	assert.equal(devices[0].pushEnabled, false);
});

test("AC4: /me reflects a role change on the next call", async (t) => {
	const { database } = await createFixture(t);
	const { key } = await (await login("member@one.test", ["settings"])).json();
	const first = await getMe(key);
	assert.equal(first.status, 200);
	assert.equal(first.headers.get("Cache-Control"), "no-store");
	const before = await first.json();
	assert.equal(before.id, "member");
	assert.equal(before.email, "member@one.test");
	assert.equal(before.name, "Member");
	assert.equal(before.role, "user");
	assert.equal(before.isPrimaryAdmin, false);
	assert.equal(before.canManageUsers, false);
	assert.equal(before.canManageDomains, false);
	assert.equal(before.driveEnabled, true);
	assert.equal(before.requireSecondFactor, false);
	assert.equal(before.totpEnabled, false);
	assert.equal(before.timeZone, null);
	assert.deepEqual(before.scopes, ["jmap", "settings"]);
	assert.equal(before.keyKind, "device");
	assert.deepEqual(before.attachmentPolicy, { maxMb: 25, cloudThresholdBytes: 3_000_000 });

	database.db.prepare("UPDATE users SET role = 'admin', can_manage_users = 1, drive_enabled = 0, time_zone = 'Europe/Berlin' WHERE id = 'member'").run();
	const after = await (await getMe(key)).json();
	assert.equal(after.role, "admin");
	assert.equal(after.canManageUsers, true);
	assert.equal(after.canManageDomains, false);
	assert.equal(after.isPrimaryAdmin, false);
	assert.equal(after.driveEnabled, false);
	assert.equal(after.timeZone, "Europe/Berlin");
	// The device key keeps its scopes: a role change never adds admin scopes.
	assert.deepEqual(after.scopes, ["jmap", "settings"]);
});

test("AC4: /me lists the account's mailboxes and respects a key's mailbox restriction", async (t) => {
	const { database } = await createFixture(t);
	const { key, keyId } = await (await login("member@one.test")).json();
	const all = (await (await getMe(key)).json()).mailboxes;
	assert.deepEqual(all.map((mailbox) => mailbox.id).sort(), ["m-main", "m-shared"]);
	assert.deepEqual(all.find((mailbox) => mailbox.id === "m-main"), { id: "m-main", address: "member@one.test", displayName: null, type: "personal", permission: "full_access", isPrimary: true });
	assert.deepEqual(all.find((mailbox) => mailbox.id === "m-shared"), { id: "m-shared", address: "team@one.test", displayName: null, type: "shared", permission: "read_only", isPrimary: false });

	database.db.prepare("UPDATE api_keys SET mailbox_scope_enabled = 1 WHERE id = ?").run(keyId);
	database.db.prepare("INSERT INTO mcp_key_mailboxes (key_id, mailbox_id) VALUES (?, 'm-shared')").run(keyId);
	const restricted = (await (await getMe(key)).json()).mailboxes;
	assert.deepEqual(restricted.map((mailbox) => mailbox.id), ["m-shared"]);
});

test("AC5: /me without a valid key is a 401, and a key without jmap is a 403", async (t) => {
	const { database } = await createFixture(t);
	const none = await getMe(null);
	assert.equal(none.status, 401);
	assert.deepEqual(await none.json(), { error: "Unauthorized" });
	assert.equal((await getMe("ep_not-a-real-key")).status, 401);

	const { key, keyId } = await (await login("member@one.test")).json();
	assert.equal((await getMe(key)).status, 200);
	database.db.prepare("UPDATE api_keys SET scopes = '[\"settings\"]' WHERE id = ?").run(keyId);
	clearApiKeyVerificationCache();
	assert.equal((await getMe(key)).status, 403);
	database.db.prepare("DELETE FROM api_keys WHERE id = ?").run(keyId);
	assert.equal((await getMe(key)).status, 401);
});

test("signing out revokes the device key at once", async (t) => {
	await createFixture(t);
	const { key } = await (await login("member@one.test")).json();
	const out = await deviceLogout(new Request("https://mail.example/api/auth/device", { method: "DELETE", headers: { Authorization: `Bearer ${key}` } }));
	assert.equal(out.status, 200);
	assert.equal((await getMe(key)).status, 401);
});
