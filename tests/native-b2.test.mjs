import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-native-b2-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The B2 routes, the admin token verifier and the grant functions run for real against an in-memory
// SQLite database, with the real TOTP and recovery-code checks. Only the environment lookup is stubbed.
await build({
	stdin: {
		contents: `
			export * as adminSession from "./src/app/api/v1/me/admin-session/route.ts";
			export * as stepUp from "./src/app/api/v1/me/step-up/route.ts";
			export { authenticateNativeRequest } from "./src/lib/api/native-auth.ts";
			export { verifyNativeAdminToken } from "./src/lib/api/native-admin-token.ts";
			export { createStepUpGrant, consumeStepUpGrant, bumpSecurityVersion } from "./src/lib/auth/webauthn/grants.ts";
			export { createDeviceKey } from "./src/lib/auth/device-keys.ts";
			export { hashPassword } from "./src/lib/auth/password.ts";
			export { generateTotpSecret, totp } from "./src/lib/auth/totp.ts";
			export { issueRecoveryCodes } from "./src/lib/auth/recovery-codes.ts";
			export { generateApiKey } from "./src/lib/api-keys.ts";
			export { getDb } from "./src/db/index.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "native-b2-entry.ts",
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
					"@/lib/cloudflare": "export function getEnv() { return globalThis.nativeB2Env; }",
				};
				builder.onResolve({ filter: /^(next\/server|@\/lib\/cloudflare)$/ }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({ contents: stubs[args.path], loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const m = await import(pathToFileURL(join(outDir, "entry.mjs")).href);

const PASSWORD = "correct horse battery";
const PASSWORD_HASH = m.hashPassword(PASSWORD);
const TOTP_SECRET = m.generateTotpSecret();
const sha256 = (value) => createHash("sha256").update(value).digest("hex");

async function createFixture(t) {
	m.clearApiKeyVerificationCache();
	const database = new m.SqliteDatabase(":memory:");
	const env = { DB: database, LOGIN_RATE_LIMIT: { limit: async () => ({ success: globalThis.nativeB2Allow !== false }) } };
	globalThis.nativeB2Env = env;
	globalThis.nativeB2Allow = true;
	t.after(() => {
		database.db.close();
		m.clearApiKeyVerificationCache();
		delete globalThis.nativeB2Env;
		delete globalThis.nativeB2Allow;
	});
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	const sql = database.db;
	const insertUser = sql.prepare(
		"INSERT INTO users (id, email, name, password_hash, role, is_primary_admin, can_manage_users, can_manage_domains, totp_secret, totp_enabled, require_second_factor, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1)",
	);
	// id, role, primary, canManageUsers, canManageDomains, totp, requireSecondFactor, password hash
	const users = [
		["admin", "admin", 1, 0, 0, true, 0, PASSWORD_HASH],
		["delegate", "admin", 0, 1, 0, true, 1, PASSWORD_HASH],
		["domains", "admin", 0, 0, 1, true, 0, PASSWORD_HASH],
		["plain", "admin", 0, 0, 0, true, 0, PASSWORD_HASH],
		["nototp", "admin", 0, 1, 0, false, 0, PASSWORD_HASH],
		["passkey", "admin", 0, 1, 0, true, 0, "!passkey-only"],
		["member", "user", 0, 0, 0, true, 0, PASSWORD_HASH],
		["target", "user", 0, 0, 0, false, 0, PASSWORD_HASH],
	];
	for (const [id, role, primary, manageUsers, manageDomains, totp, require, hash] of users) {
		insertUser.run(id, `${id}@one.test`, id, hash, role, primary, manageUsers, manageDomains, totp ? TOTP_SECRET : null, totp ? 1 : 0, require);
	}
	let counter = 0;
	return {
		sql,
		env,
		async key(userId) {
			const { id, key } = await m.createDeviceKey(env, userId, `Phone ${(counter += 1)}`, ["jmap"]);
			return { id, key };
		},
		async legacyKey(userId) {
			const issued = await m.generateApiKey();
			sql.prepare("INSERT INTO api_keys (id, user_id, name, prefix, key_hash, key_sha256, kind, scopes, mailbox_scope_enabled, created_at) VALUES ('legacy', ?, 'App', ?, ?, ?, 'legacy', '[\"jmap\"]', 0, 1)").run(userId, issued.prefix, issued.hash, issued.sha256);
			return { id: "legacy", key: issued.fullKey };
		},
		/** Signs in the way the app does and returns the admin token. */
		async adminToken(userId, key) {
			const response = await m.adminSession.POST(post(key, "/api/v1/me/admin-session", { password: PASSWORD, code: await m.totp(TOTP_SECRET) }));
			assert.equal(response.status, 200, `admin-session for ${userId}`);
			return response.json();
		},
	};
}

function post(secret, path, body, headers = {}) {
	return new Request(`https://mail.example${path}`, {
		method: "POST",
		headers: { "Content-Type": "application/json", ...(secret ? { Authorization: `Bearer ${secret}` } : {}), ...headers },
		body: JSON.stringify(body),
	});
}
const probe = (env, secret, scope, token) =>
	m.authenticateNativeRequest(env, new Request("https://mail.example/api/v1/probe", { headers: { Authorization: `Bearer ${secret}`, ...(token ? { "X-Tarle-Admin-Token": token } : {}) } }), scope);
const del = (secret, token) =>
	m.adminSession.DELETE(new Request("https://mail.example/api/v1/me/admin-session", { method: "DELETE", headers: { Authorization: `Bearer ${secret}`, ...(token ? { "X-Tarle-Admin-Token": token } : {}) } }));
const stepUp = (secret, token, body) => m.stepUp.POST(post(secret, "/api/v1/me/step-up", body, token ? { "X-Tarle-Admin-Token": token } : {}));
const body = async (response) => response.json();

test("AC1: admin-session without a code is 401, with a wrong code 401, with a code it returns a token", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("admin");
	let response = await m.adminSession.POST(post(key, "/api/v1/me/admin-session", { password: PASSWORD }));
	assert.equal(response.status, 401);
	assert.deepEqual(await body(response), { error: "verification_required" });
	response = await m.adminSession.POST(post(key, "/api/v1/me/admin-session", { password: PASSWORD, code: "000000" }));
	assert.equal(response.status, 401);
	assert.deepEqual(await body(response), { error: "code_mismatch" });
	response = await m.adminSession.POST(post(key, "/api/v1/me/admin-session", { password: "wrong password", code: await m.totp(TOTP_SECRET) }));
	assert.equal(response.status, 400);
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM native_admin_tokens").get().n, 0);
	// requireSecondFactor is off for this admin: the code is needed anyway.
	response = await m.adminSession.POST(post(key, "/api/v1/me/admin-session", { password: PASSWORD, code: await m.totp(TOTP_SECRET) }));
	assert.equal(response.status, 200);
	assert.equal(response.headers.get("Cache-Control"), "no-store");
	const token = await body(response);
	assert.deepEqual(token.scopes, ["admin:users", "admin:domains", "admin:system"]);
	assert.ok(/^[A-Za-z0-9_-]{43}$/.test(token.adminToken), "32 random bytes, base64url");
	const hours = (new Date(token.expiresAt).getTime() - Date.now()) / 3_600_000;
	assert.ok(hours > 11.9 && hours <= 12, `expires in ${hours} hours`);
});

test("a recovery code works as the second factor, and only once", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("admin");
	const [code] = await m.issueRecoveryCodes(f.env, "admin");
	const first = await m.adminSession.POST(post(key, "/api/v1/me/admin-session", { password: PASSWORD, code }));
	assert.equal(first.status, 200);
	const again = await m.adminSession.POST(post(key, "/api/v1/me/admin-session", { password: PASSWORD, code }));
	assert.equal(again.status, 401);
});

test("the token is stored as a hash only", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("admin");
	const { adminToken } = await f.adminToken("admin", key);
	const row = f.sql.prepare("SELECT * FROM native_admin_tokens").get();
	assert.equal(row.token_hash, sha256(adminToken));
	assert.ok(!JSON.stringify(row).includes(adminToken));
});

test("non-admin, legacy key, no TOTP, passkey-only and admin without rights are refused", async (t) => {
	const f = await createFixture(t);
	const attempt = async (key) => m.adminSession.POST(post(key, "/api/v1/me/admin-session", { password: PASSWORD, code: await m.totp(TOTP_SECRET) }));

	let response = await attempt((await f.key("member")).key);
	assert.equal(response.status, 403);
	assert.deepEqual(await body(response), { error: "admin_required" });

	response = await attempt((await f.legacyKey("admin")).key);
	assert.equal(response.status, 403);
	assert.deepEqual(await body(response), { error: "device_key_required" });

	response = await attempt((await f.key("nototp")).key);
	assert.equal(response.status, 403);
	assert.deepEqual(await body(response), { error: "totp_required" });

	response = await attempt((await f.key("passkey")).key);
	assert.equal(response.status, 403);
	assert.deepEqual(await body(response), { error: "passkey_only" });

	response = await attempt((await f.key("plain")).key);
	assert.equal(response.status, 403);
	assert.deepEqual(await body(response), { error: "no_admin_scopes" });

	response = await attempt("ep_unknown");
	assert.equal(response.status, 401);
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM native_admin_tokens").get().n, 0);
});

test("the rate limit answers 429 before any credential is checked", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("admin");
	globalThis.nativeB2Allow = false;
	const response = await m.adminSession.POST(post(key, "/api/v1/me/admin-session", { password: PASSWORD, code: await m.totp(TOTP_SECRET) }));
	assert.equal(response.status, 429);
	assert.equal(response.headers.get("Retry-After"), "60");
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM native_admin_tokens").get().n, 0);
});

test("scopes follow the role: delegated admins get only what they were granted", async (t) => {
	const f = await createFixture(t);
	const delegate = await f.adminToken("delegate", (await f.key("delegate")).key);
	assert.deepEqual(delegate.scopes, ["admin:users"]);
	const domains = await f.adminToken("domains", (await f.key("domains")).key);
	assert.deepEqual(domains.scopes, ["admin:domains"]);
});

test("the token opens admin routes of its scopes only, on its own key", async (t) => {
	const f = await createFixture(t);
	const a = await f.key("delegate");
	const { adminToken } = await f.adminToken("delegate", a.key);
	const ok = await probe(f.env, a.key, "admin:users", adminToken);
	assert.equal(ok.user.id, "delegate");
	// The device key itself never carries the scope, and neither does a missing or made-up token.
	for (const token of [undefined, "made-up-token"]) {
		const denied = await probe(f.env, a.key, "admin:users", token);
		assert.equal(denied.status, 403);
	}
	// A scope the role does not have is refused even with a valid token.
	for (const scope of ["admin:domains", "admin:system"]) {
		const denied = await probe(f.env, a.key, scope, adminToken);
		assert.equal(denied.status, 403, scope);
		assert.deepEqual(await denied.json(), { error: "Invalid admin token" });
	}
	// The token of key A does not work with key B of the same user.
	const b = await f.key("delegate");
	const other = await probe(f.env, b.key, "admin:users", adminToken);
	assert.equal(other.status, 403);
	assert.deepEqual(await other.json(), { error: "Invalid admin token" });
	// Nor with another user's key.
	const stranger = await f.key("admin");
	assert.equal((await probe(f.env, stranger.key, "admin:users", adminToken)).status, 403);
});

test("a legacy key never reaches an admin scope", async (t) => {
	const f = await createFixture(t);
	const { adminToken } = await f.adminToken("admin", (await f.key("admin")).key);
	const legacy = await f.legacyKey("admin");
	const denied = await probe(f.env, legacy.key, "admin:users", adminToken);
	assert.equal(denied.status, 403);
	assert.deepEqual(await denied.json(), { error: "Forbidden" });
});

test("AC2: the token dies with the device key", async (t) => {
	const f = await createFixture(t);
	const { id, key } = await f.key("admin");
	const { adminToken } = await f.adminToken("admin", key);
	assert.equal((await probe(f.env, key, "admin:system", adminToken)).user.id, "admin");
	f.sql.prepare("DELETE FROM api_keys WHERE id = ?").run(id);
	assert.equal((await probe(f.env, key, "admin:system", adminToken)).status, 401);
	assert.equal(await m.verifyNativeAdminToken(f.env, adminToken, { userId: "admin", keyId: id, scope: "admin:system" }), false);
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM native_admin_tokens").get().n, 0);
});

test("the token expires after 12 hours", async (t) => {
	const f = await createFixture(t);
	const { id, key } = await f.key("admin");
	const { adminToken } = await f.adminToken("admin", key);
	const context = { userId: "admin", keyId: id, scope: "admin:users" };
	t.mock.timers.enable({ apis: ["Date"], now: Date.now() + 12 * 3_600_000 - 60_000 });
	assert.equal(await m.verifyNativeAdminToken(f.env, adminToken, context), true);
	t.mock.timers.setTime(Date.now() + 120_000);
	assert.equal(await m.verifyNativeAdminToken(f.env, adminToken, context), false);
	t.mock.timers.reset();
});

test("a security change (password, second factor) invalidates the token", async (t) => {
	const f = await createFixture(t);
	const { id, key } = await f.key("admin");
	const { adminToken } = await f.adminToken("admin", key);
	await m.bumpSecurityVersion(m.getDb(f.env), "admin");
	assert.equal(await m.verifyNativeAdminToken(f.env, adminToken, { userId: "admin", keyId: id, scope: "admin:users" }), false);
	assert.equal((await probe(f.env, key, "admin:users", adminToken)).status, 403);
	// A fresh sign-in under the new version works again.
	const fresh = await f.adminToken("admin", key);
	assert.equal((await probe(f.env, key, "admin:users", fresh.adminToken)).user.id, "admin");
});

test("a role change takes effect on the next request", async (t) => {
	const f = await createFixture(t);
	const { id, key } = await f.key("delegate");
	const { adminToken } = await f.adminToken("delegate", key);
	const context = { userId: "delegate", keyId: id, scope: "admin:users" };
	assert.equal(await m.verifyNativeAdminToken(f.env, adminToken, context), true);
	// Rights removed, role kept: the scope is gone.
	f.sql.prepare("UPDATE users SET can_manage_users = 0 WHERE id = 'delegate'").run();
	assert.equal(await m.verifyNativeAdminToken(f.env, adminToken, context), false);
	f.sql.prepare("UPDATE users SET can_manage_users = 1 WHERE id = 'delegate'").run();
	assert.equal(await m.verifyNativeAdminToken(f.env, adminToken, context), true);
	// Demoted to user: refused before the verifier is even asked.
	f.sql.prepare("UPDATE users SET role = 'user' WHERE id = 'delegate'").run();
	assert.equal(await m.verifyNativeAdminToken(f.env, adminToken, context), false);
	assert.equal((await probe(f.env, key, "admin:users", adminToken)).status, 403);
	// Disabled accounts fail too.
	f.sql.prepare("UPDATE users SET role = 'admin', disabled = 1 WHERE id = 'delegate'").run();
	assert.equal((await probe(f.env, key, "admin:users", adminToken)).status, 401);
});

test("DELETE revokes the presented token, or every token of the key without the header", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("admin");
	const other = await f.key("admin");
	const otherToken = await f.adminToken("admin", other.key);
	const first = await f.adminToken("admin", key);
	// A new sign-in on the same key replaces the previous token.
	const second = await f.adminToken("admin", key);
	assert.equal((await probe(f.env, key, "admin:users", first.adminToken)).status, 403);
	assert.equal((await probe(f.env, key, "admin:users", second.adminToken)).user.id, "admin");

	assert.equal((await del(key, "made-up")).status, 200);
	assert.equal((await probe(f.env, key, "admin:users", second.adminToken)).user.id, "admin");
	assert.equal((await del(key, second.adminToken)).status, 200);
	assert.equal((await probe(f.env, key, "admin:users", second.adminToken)).status, 403);

	const third = await f.adminToken("admin", key);
	assert.equal((await del(key)).status, 200);
	assert.equal((await probe(f.env, key, "admin:users", third.adminToken)).status, 403);
	// Another device's token is not touched.
	assert.equal((await probe(f.env, other.key, "admin:users", otherToken.adminToken)).user.id, "admin");
	assert.equal((await del("ep_unknown")).status, 401);
});

test("step-up: needs an admin token, a native action, the password and (when required) the code", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("delegate");
	const { adminToken } = await f.adminToken("delegate", key);
	const valid = { password: PASSWORD, code: await m.totp(TOTP_SECRET), action: "admin.password_reset", targetUserId: "target" };

	assert.equal((await stepUp(key, undefined, valid)).status, 403);
	assert.equal((await stepUp(key, "made-up", valid)).status, 403);
	// Admin rights without admin:users cannot use it.
	const domains = await f.key("domains");
	const domainsToken = await f.adminToken("domains", domains.key);
	assert.equal((await stepUp(domains.key, domainsToken.adminToken, valid)).status, 403);

	for (const action of ["password.set", "password.remove", "mfa.disable", "mfa.enroll", "mfa.codes", "passkey.add", "passkey.remove", "second_factor.toggle"]) {
		const response = await stepUp(key, adminToken, { ...valid, action });
		assert.equal(response.status, 400, action);
	}
	assert.equal((await stepUp(key, adminToken, { ...valid, action: "bogus" })).status, 400);
	assert.equal((await stepUp(key, adminToken, { ...valid, password: "wrong" })).status, 400);
	// The delegate has requireSecondFactor on: the code is required.
	assert.equal((await stepUp(key, adminToken, { ...valid, code: undefined })).status, 401);
	assert.equal((await stepUp(key, adminToken, { ...valid, code: "000000" })).status, 401);
	assert.equal((await stepUp(key, adminToken, { ...valid, targetUserId: "nobody" })).status, 400);
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM auth_step_ups").get().n, 0);

	globalThis.nativeB2Allow = false;
	assert.equal((await stepUp(key, adminToken, valid)).status, 429);
	globalThis.nativeB2Allow = true;

	const response = await stepUp(key, adminToken, valid);
	assert.equal(response.status, 200);
	assert.equal(response.headers.get("Cache-Control"), "no-store");
	const { stepUpToken } = await body(response);
	assert.ok(stepUpToken.length >= 8);
	const grant = f.sql.prepare("SELECT * FROM auth_step_ups").get();
	assert.equal(grant.purpose, "admin.password_reset");
	assert.equal(grant.target_user_id, "target");
	assert.equal(grant.user_id, "delegate");
});

test("AC3: a native grant is spent once, for its action, target and key only", async (t) => {
	const f = await createFixture(t);
	const a = await f.key("delegate");
	const b = await f.key("delegate");
	const { adminToken } = await f.adminToken("delegate", a.key);
	const mint = async (extra = {}) => {
		const response = await stepUp(a.key, adminToken, { password: PASSWORD, code: await m.totp(TOTP_SECRET), action: "admin.password_reset", targetUserId: "target", ...extra });
		assert.equal(response.status, 200);
		return (await body(response)).stepUpToken;
	};
	const spend = (token, overrides = {}) =>
		m.consumeStepUpGrant(f.env, { token, userId: "delegate", keyId: a.id, action: "admin.password_reset", targetUserId: "target", ...overrides });

	// Wrong action, foreign target, no target, other key, other user: all refused, and none burns the grant.
	const token = await mint();
	assert.equal(await spend(token, { action: "admin.recovery_link" }), false);
	assert.equal(await spend(token, { targetUserId: "member" }), false);
	assert.equal(await spend(token, { targetUserId: undefined }), false);
	assert.equal(await spend(token, { keyId: b.id }), false);
	assert.equal(await spend(token, { userId: "admin" }), false);
	assert.equal(await spend("not-a-grant"), false);
	assert.equal(await spend(token), true);
	assert.equal(await spend(token), false, "single use");

	// A grant bound to a key is not valid for a session, and a session grant not for a key.
	const keyGrant = await mint({ action: "admin.recovery_link" });
	const sessionGrant = await m.createStepUpGrant(f.env, { userId: "delegate", sessionToken: "web-session", action: "admin.recovery_link", targetUserId: "target", expectedActorSecurityVersion: 0 });
	const as = { action: "admin.recovery_link" };
	assert.equal(await m.consumeStepUpGrant(f.env, { token: keyGrant, userId: "delegate", sessionToken: "web-session", targetUserId: "target", ...as }), false);
	assert.equal(await m.consumeStepUpGrant(f.env, { token: sessionGrant, userId: "delegate", keyId: a.id, targetUserId: "target", ...as }), false);
	assert.equal(await m.consumeStepUpGrant(f.env, { token: sessionGrant, userId: "delegate", sessionToken: "other-session", targetUserId: "target", ...as }), false);
	assert.equal(await m.consumeStepUpGrant(f.env, { token: sessionGrant, userId: "delegate", sessionToken: "web-session", targetUserId: "target", ...as }), true);
	assert.equal(await m.consumeStepUpGrant(f.env, { token: keyGrant, userId: "delegate", keyId: a.id, targetUserId: "target", ...as }), true);

	// A security change of the target or the actor kills an outstanding grant.
	const stale = await mint();
	await m.bumpSecurityVersion(m.getDb(f.env), "target");
	assert.equal(await spend(stale), false);
});
