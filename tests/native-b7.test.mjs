import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "node_modules", "native-b7-test-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The v1 admin routes, the web routes they share handlers with, the admin token verifier and the step-up
// grants run for real against an in-memory SQLite database. Only the environment lookup is stubbed.
await build({
	stdin: {
		contents: `
			export * as accountsV1 from "./src/app/api/v1/admin/accounts/route.ts";
			export * as accountV1 from "./src/app/api/v1/admin/accounts/[id]/route.ts";
			export * as recoveryV1 from "./src/app/api/v1/admin/accounts/[id]/recovery/route.ts";
			export * as restoreV1 from "./src/app/api/v1/admin/accounts/[id]/restore/route.ts";
			export * as mailboxesV1 from "./src/app/api/v1/admin/mailboxes/route.ts";
			export * as mailboxV1 from "./src/app/api/v1/admin/mailboxes/[id]/route.ts";
			export * as ownershipV1 from "./src/app/api/v1/admin/mailboxes/[id]/ownership/route.ts";
			export * as accessV1 from "./src/app/api/v1/admin/mailboxes/[id]/access/route.ts";
			export * as aliasesV1 from "./src/app/api/v1/admin/mailboxes/[id]/aliases/route.ts";
			export * as storageV1 from "./src/app/api/v1/admin/mailboxes/[id]/storage/route.ts";
			export * as accountMailboxesV1 from "./src/app/api/v1/admin/accounts/[id]/mailboxes/route.ts";
			export * as accountMailboxesWeb from "./src/app/api/accounts/[id]/mailboxes/route.ts";
			export * as accountsWeb from "./src/app/api/accounts/route.ts";
			export * as accountWeb from "./src/app/api/accounts/[id]/route.ts";
			export * as recoveryWeb from "./src/app/api/accounts/[id]/recovery/route.ts";
			export * as mailboxWeb from "./src/app/api/mailboxes/[id]/route.ts";
			export * as accessWeb from "./src/app/api/mailboxes/[id]/access/route.ts";
			export * as aliasesWeb from "./src/app/api/mailboxes/[id]/aliases/route.ts";
			export * as ownershipWeb from "./src/app/api/mailboxes/[id]/ownership/route.ts";
			export * as adminSession from "./src/app/api/v1/me/admin-session/route.ts";
			export * as stepUp from "./src/app/api/v1/me/step-up/route.ts";
			export { createStepUpGrant } from "./src/lib/auth/webauthn/grants.ts";
			export { createDeviceKey } from "./src/lib/auth/device-keys.ts";
			export { createSession } from "./src/lib/auth/session.ts";
			export { hashPassword } from "./src/lib/auth/password.ts";
			export { generateTotpSecret, totp } from "./src/lib/auth/totp.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "native-b7-entry.ts",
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
					"@/lib/cloudflare": "export function getEnv() { return globalThis.nativeB7Env; }",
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
const ctx = (id) => ({ params: Promise.resolve({ id }) });

async function createFixture(t) {
	m.clearApiKeyVerificationCache();
	const database = new m.SqliteDatabase(":memory:");
	const env = { DB: database, LOGIN_RATE_LIMIT: { limit: async () => ({ success: true }) } };
	globalThis.nativeB7Env = env;
	t.after(() => {
		database.db.close();
		m.clearApiKeyVerificationCache();
		delete globalThis.nativeB7Env;
	});
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	const sql = database.db;
	const insertUser = sql.prepare(
		"INSERT INTO users (id, email, name, password_hash, role, is_primary_admin, can_manage_users, can_manage_mailboxes, created_by_user_id, totp_secret, totp_enabled, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?, 1)",
	);
	// id, role, primary, canManageUsers, createdBy, totp, password hash
	const users = [
		["admin", "admin", 1, 0, null, true, PASSWORD_HASH],
		["delegate", "admin", 0, 1, "admin", true, PASSWORD_HASH],
		["otheradmin", "admin", 0, 0, "admin", false, PASSWORD_HASH],
		["member", "user", 0, 0, "admin", false, PASSWORD_HASH],
		["target", "user", 0, 0, "admin", false, PASSWORD_HASH],
		["victim", "user", 0, 0, "admin", false, PASSWORD_HASH],
		["passkey", "user", 0, 0, "admin", false, "!passkey-only"],
	];
	for (const [id, role, primary, manageUsers, createdBy, totp, hash] of users) {
		insertUser.run(id, `${id}@one.test`, id, hash, role, primary, manageUsers, createdBy, totp ? TOTP_SECRET : null, totp ? 1 : 0);
	}
	sql.prepare("INSERT INTO domains (id, user_id, hostname, zone_id, status, created_at) VALUES ('d1', 'admin', 'one.test', 'manual', 'active', 1)").run();
	const insertMailbox = sql.prepare("INSERT INTO mailboxes (id, user_id, domain_id, local_part, type, created_at) VALUES (?, ?, 'd1', ?, ?, 1)");
	for (const id of ["member", "target", "victim", "passkey"]) insertMailbox.run(`m-${id}`, id, id, "personal");
	insertMailbox.run("m-work", "member", "work", "personal");
	insertMailbox.run("m-work2", "member", "work2", "personal");
	insertMailbox.run("m-team1", "admin", "team1", "shared");
	insertMailbox.run("m-team2", "admin", "team2", "shared");
	insertMailbox.run("m-team3", "admin", "team3", "shared");
	let counter = 0;
	return {
		sql,
		env,
		session: (userId) => m.createSession(env, userId),
		/** A device key for the user, signed in as an admin the way the app does it. */
		async admin(userId) {
			const { id, key } = await m.createDeviceKey(env, userId, `Phone ${(counter += 1)}`, ["jmap"]);
			const response = await m.adminSession.POST(request(key, "POST", "/api/v1/me/admin-session", { password: PASSWORD, code: await m.totp(TOTP_SECRET) }));
			assert.equal(response.status, 200, `admin-session for ${userId}`);
			const { adminToken } = await response.json();
			const headers = { Authorization: `Bearer ${key}`, "X-Tarle-Admin-Token": adminToken };
			return {
				id,
				key,
				adminToken,
				/** A native request as this admin. */
				call: (method, path, body) => request(null, method, path, body, headers),
				/** Mints a step-up token the way the app does: password, then the grant bound to this key. */
				async stepUp(action, targetUserId) {
					const response = await m.stepUp.POST(request(null, "POST", "/api/v1/me/step-up", { password: PASSWORD, action, targetUserId }, headers));
					assert.equal(response.status, 200, `step-up ${action}`);
					return (await response.json()).stepUpToken;
				},
			};
		},
	};
}

function request(secret, method, path, body, headers = {}) {
	return new Request(`https://mail.example${path}`, {
		method,
		headers: { "Content-Type": "application/json", ...(secret ? { Authorization: `Bearer ${secret}` } : {}), ...headers },
		...(body === undefined ? {} : { body: JSON.stringify(body) }),
	});
}
const web = (session, method, path, body) => request(session, method, path, body);
const first = (sql, query, ...args) => sql.prepare(query).get(...args);
const accountBody = (overrides = {}) => ({ name: "Renamed", role: "user", disabled: false, canManageMailboxes: true, ...overrides });
const audits = (sql, action) => sql.prepare("SELECT actor_user_id, target_user_id, mailbox_id, metadata FROM audit_logs WHERE action = ?").all(action);

test("401 without a key, 403 without an admin token or with a made-up one, on every route", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.admin("admin");
	const routes = [
		[m.accountsV1.GET, "GET", "/api/v1/admin/accounts"],
		[m.accountsV1.POST, "POST", "/api/v1/admin/accounts"],
		[m.accountsV1.DELETE, "DELETE", "/api/v1/admin/accounts"],
		[m.accountV1.GET, "GET", "/api/v1/admin/accounts/target", ctx("target")],
		[m.accountV1.PATCH, "PATCH", "/api/v1/admin/accounts/target", ctx("target")],
		[m.recoveryV1.POST, "POST", "/api/v1/admin/accounts/target/recovery", ctx("target")],
		[m.restoreV1.POST, "POST", "/api/v1/admin/accounts/target/restore", ctx("target")],
		[m.mailboxesV1.POST, "POST", "/api/v1/admin/mailboxes"],
		[m.accountMailboxesV1.GET, "GET", "/api/v1/admin/accounts/member/mailboxes", ctx("member")],
		[m.mailboxV1.GET, "GET", "/api/v1/admin/mailboxes/m-team1", ctx("m-team1")],
		[m.mailboxV1.PATCH, "PATCH", "/api/v1/admin/mailboxes/m-team1", ctx("m-team1")],
		[m.mailboxV1.DELETE, "DELETE", "/api/v1/admin/mailboxes/m-team1", ctx("m-team1")],
		[m.ownershipV1.GET, "GET", "/api/v1/admin/mailboxes/m-team1/ownership", ctx("m-team1")],
		[m.ownershipV1.POST, "POST", "/api/v1/admin/mailboxes/m-team1/ownership", ctx("m-team1")],
		[m.accessV1.GET, "GET", "/api/v1/admin/mailboxes/m-team1/access", ctx("m-team1")],
		[m.accessV1.POST, "POST", "/api/v1/admin/mailboxes/m-team1/access", ctx("m-team1")],
		[m.accessV1.DELETE, "DELETE", "/api/v1/admin/mailboxes/m-team1/access?userId=member", ctx("m-team1")],
		[m.aliasesV1.GET, "GET", "/api/v1/admin/mailboxes/m-team1/aliases", ctx("m-team1")],
		[m.aliasesV1.POST, "POST", "/api/v1/admin/mailboxes/m-team1/aliases", ctx("m-team1")],
		[m.aliasesV1.DELETE, "DELETE", "/api/v1/admin/mailboxes/m-team1/aliases?aliasId=x", ctx("m-team1")],
		[m.storageV1.GET, "GET", "/api/v1/admin/mailboxes/m-team1/storage", ctx("m-team1")],
	];
	for (const [handler, method, path, params] of routes) {
		const body = method === "GET" ? undefined : {};
		const none = await handler(request(null, method, path, body), params);
		assert.equal(none.status, 401, `${method} ${path} without key`);
		const noToken = await handler(request(key, method, path, body), params);
		assert.equal(noToken.status, 403, `${method} ${path} without admin token`);
		assert.deepEqual(await noToken.json(), { error: "Admin token required" });
		const madeUp = await handler(request(key, method, path, body, { "X-Tarle-Admin-Token": "made-up" }), params);
		assert.equal(madeUp.status, 403, `${method} ${path} made-up token`);
	}
});

test("a non-admin cannot get an admin token, and a device key of a non-admin never passes", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const { key } = await (async () => {
		const issued = await m.createDeviceKey(f.env, "member", "Phone", ["jmap"]);
		return { key: issued.key };
	})();
	const attempt = await m.adminSession.POST(request(key, "POST", "/api/v1/me/admin-session", { password: PASSWORD, code: await m.totp(TOTP_SECRET) }));
	assert.equal(attempt.status, 403);
	// An admin's token on a non-admin's key, or the admin's own key without the token, is refused.
	const stolen = await m.accountsV1.GET(request(key, "GET", "/api/v1/admin/accounts", undefined, { "X-Tarle-Admin-Token": admin.adminToken }));
	assert.equal(stolen.status, 403);
	// A session token (web) is not a device key.
	const session = await f.session("admin");
	const viaSession = await m.accountsV1.GET(request(session, "GET", "/api/v1/admin/accounts", undefined, { "X-Tarle-Admin-Token": admin.adminToken }));
	assert.ok([401, 403].includes(viaSession.status));
});

test("a key limited to mailboxes cannot administer", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	f.sql.prepare("UPDATE api_keys SET mailbox_scope_enabled = 1 WHERE id = ?").run(admin.id);
	f.sql.prepare("INSERT INTO mcp_key_mailboxes (key_id, mailbox_id) VALUES (?, 'm-team1')").run(admin.id);
	const response = await m.accountsV1.GET(admin.call("GET", "/api/v1/admin/accounts"));
	assert.equal(response.status, 403);
});

test("accounts: list with seats, read, and the same fields as the web", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const session = await f.session("admin");
	const native = await m.accountsV1.GET(admin.call("GET", "/api/v1/admin/accounts"));
	const webList = await m.accountsWeb.GET(web(session, "GET", "/api/accounts"));
	assert.equal(native.status, 200);
	const nativeBody = await native.json();
	assert.deepEqual(nativeBody, await webList.json());
	assert.equal(nativeBody.accounts.length, 7);
	assert.deepEqual(nativeBody.seats, { limit: null, used: 7 });
	const one = await m.accountV1.GET(admin.call("GET", "/api/v1/admin/accounts/target"), ctx("target"));
	const oneWeb = await m.accountWeb.GET(web(session, "GET", "/api/accounts/target"), ctx("target"));
	assert.deepEqual(await one.json(), await oneWeb.json());
	assert.equal((await m.accountV1.GET(admin.call("GET", "/api/v1/admin/accounts/nobody"), ctx("nobody"))).status, 404);
});

test("create account: same stored result as the web route", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const session = await f.session("admin");
	const body = (username) => ({ username, domainId: "d1", password: "a-long-password", role: "user", useAllDomains: false, aliases: [{ domainId: "d1", localPart: `${username}-alias` }] });

	const native = await m.accountsV1.POST(admin.call("POST", "/api/v1/admin/accounts", body("appuser")));
	const webResponse = await m.accountsWeb.POST(web(session, "POST", "/api/accounts", body("webuser")));
	assert.equal(native.status, 201);
	assert.equal(webResponse.status, 201);

	const snapshot = (name) => ({
		user: first(f.sql, "SELECT role, disabled, created_by_user_id, can_manage_users, can_manage_domains, remote_content_mode, name = ? AS named FROM users WHERE email = ?", name, `${name}@one.test`),
		mailbox: first(f.sql, "SELECT type, use_all_domains, display_name = ? AS named FROM mailboxes WHERE local_part = ?", name, name),
		aliases: f.sql.prepare("SELECT domain_id, local_part = ? AS named FROM mailbox_aliases WHERE local_part = ?").all(`${name}-alias`, `${name}-alias`),
	});
	assert.deepEqual(snapshot("appuser"), snapshot("webuser"));
	assert.equal(snapshot("appuser").user.created_by_user_id, "admin");
	assert.equal(snapshot("appuser").aliases.length, 1);
	const nativeAccount = (await native.json()).account;
	assert.equal(nativeAccount.email, "appuser@one.test");
	// A duplicate is 409 on both.
	assert.equal((await m.accountsV1.POST(admin.call("POST", "/api/v1/admin/accounts", body("appuser")))).status, 409);
	assert.equal((await m.accountsV1.POST(admin.call("POST", "/api/v1/admin/accounts", { username: "x" }))).status, 400);
});

test("delegated admin (canManageUsers) cannot create admins, change roles or manage admins", async (t) => {
	const f = await createFixture(t);
	const delegate = await f.admin("delegate");
	const create = (role, username) => m.accountsV1.POST(delegate.call("POST", "/api/v1/admin/accounts", { username, domainId: "d1", password: "a-long-password", role }));

	let response = await create("admin", "newadmin");
	assert.equal(response.status, 403);
	assert.deepEqual(await response.json(), { error: "Only the primary admin can create admin accounts" });
	assert.equal(first(f.sql, "SELECT count(*) AS n FROM users WHERE email = 'newadmin@one.test'").n, 0);
	assert.equal((await create("user", "newuser")).status, 201);

	// Plain users can be edited, but not given the admin role.
	response = await m.accountV1.PATCH(delegate.call("PATCH", "/api/v1/admin/accounts/target", accountBody({ role: "admin" })), ctx("target"));
	assert.equal(response.status, 403);
	assert.deepEqual(await response.json(), { error: "Only the primary admin can change roles" });
	assert.equal(first(f.sql, "SELECT role FROM users WHERE id = 'target'").role, "user");
	// Admins (the primary included) are out of reach: no edit, no demotion, no recovery link, no delete.
	for (const id of ["otheradmin", "admin"]) {
		response = await m.accountV1.PATCH(delegate.call("PATCH", `/api/v1/admin/accounts/${id}`, accountBody({ role: "user", disabled: true })), ctx(id));
		assert.equal(response.status, 403, id);
		assert.deepEqual(await response.json(), { error: "Only the primary admin can manage admin accounts" });
	}
	assert.equal(first(f.sql, "SELECT role, disabled FROM users WHERE id = 'otheradmin'").role, "admin");
	response = await m.recoveryV1.POST(delegate.call("POST", "/api/v1/admin/accounts/otheradmin/recovery", { stepUpToken: "x".repeat(12) }), ctx("otheradmin"));
	assert.equal(response.status, 403);
	response = await m.accountsV1.DELETE(delegate.call("DELETE", "/api/v1/admin/accounts", { ids: ["otheradmin"] }));
	assert.equal(response.status, 403);
	// Domain and user-management rights stay with the primary admin: the fields are ignored.
	response = await m.accountV1.PATCH(delegate.call("PATCH", "/api/v1/admin/accounts/target", accountBody({ canManageUsers: true, canManageDomains: true })), ctx("target"));
	assert.equal(response.status, 200);
	assert.deepEqual(first(f.sql, "SELECT can_manage_users, can_manage_domains FROM users WHERE id = 'target'"), { can_manage_users: 0, can_manage_domains: 0 });
});

test("patch: disabling an account stores what the web route stores", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const session = await f.session("admin");
	const body = accountBody({ disabled: true, driveEnabled: false, calendarEnabled: false, forwardingEmail: "away@example.com", name: "Gone" });

	const native = await m.accountV1.PATCH(admin.call("PATCH", "/api/v1/admin/accounts/target", body), ctx("target"));
	const webResponse = await m.accountWeb.PATCH(web(session, "PATCH", "/api/accounts/victim", body), ctx("victim"));
	assert.equal(native.status, 200);
	assert.equal(webResponse.status, 200);
	const columns = "role, disabled, name, can_manage_mailboxes, drive_enabled, calendar_enabled, forwarding_email";
	assert.deepEqual(first(f.sql, `SELECT ${columns} FROM users WHERE id = 'target'`), first(f.sql, `SELECT ${columns} FROM users WHERE id = 'victim'`));
	assert.equal(first(f.sql, "SELECT disabled FROM users WHERE id = 'target'").disabled, 1);
	// The primary admin cannot be disabled, as on the web.
	await m.accountV1.PATCH(admin.call("PATCH", "/api/v1/admin/accounts/admin", accountBody({ role: "user", disabled: true })), ctx("admin"));
	assert.deepEqual(first(f.sql, "SELECT role, disabled FROM users WHERE id = 'admin'"), { role: "admin", disabled: 0 });
});

test("password reset needs a step-up grant of this key, this action and this target", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const otherDevice = await f.admin("admin");
	const reset = (id, extra = {}, who = admin) => m.accountV1.PATCH(who.call("PATCH", `/api/v1/admin/accounts/${id}`, accountBody({ password: "brand-new-password", ...extra })), ctx(id));
	const hashOf = (id) => first(f.sql, "SELECT password_hash AS h FROM users WHERE id = ?", id).h;
	const before = hashOf("target");

	// Without a token.
	let response = await reset("target");
	assert.equal(response.status, 401);
	assert.equal((await response.json()).code, "verification_required");
	// Made-up token.
	assert.equal((await reset("target", { stepUpToken: "made-up-token" })).status, 401);
	// Right target, wrong action.
	assert.equal((await reset("target", { stepUpToken: await admin.stepUp("admin.recovery_link", "target") })).status, 401);
	// Right action, another target.
	assert.equal((await reset("target", { stepUpToken: await admin.stepUp("admin.password_reset", "member") })).status, 401);
	// Right action and target, minted by another device key of the same admin.
	assert.equal((await reset("target", { stepUpToken: await otherDevice.stepUp("admin.password_reset", "target") })).status, 401);
	// A grant minted for a browser session cannot be spent natively.
	const sessionToken = await f.session("admin");
	const webGrant = await m.createStepUpGrant(f.env, { sessionToken, userId: "admin", action: "admin.password_reset", targetUserId: "target", expectedActorSecurityVersion: 0 });
	assert.equal((await reset("target", { stepUpToken: webGrant })).status, 401);
	assert.equal(hashOf("target"), before, "nothing changed on any rejected attempt");
	assert.equal(audits(f.sql, "auth.admin_password_reset").length, 0);

	// Correct grant: the password changes, the target's sessions end, one audit entry is written.
	await f.session("target");
	await f.session("target");
	assert.equal(first(f.sql, "SELECT count(*) AS n FROM sessions WHERE user_id = 'target'").n, 2);
	const targetDevice = await m.createDeviceKey(f.env, "target", "Phone", ["jmap"]);
	const token = await admin.stepUp("admin.password_reset", "target");
	response = await reset("target", { stepUpToken: token });
	assert.equal(response.status, 200);
	assert.notEqual(hashOf("target"), before);
	assert.equal(first(f.sql, "SELECT count(*) AS n FROM sessions WHERE user_id = 'target'").n, 0);
	assert.equal(first(f.sql, "SELECT count(*) AS n FROM api_keys WHERE id = ?", targetDevice.id).n, 0, "device keys of the target are revoked too");
	const entries = audits(f.sql, "auth.admin_password_reset");
	assert.equal(entries.length, 1);
	assert.equal(entries[0].actor_user_id, "admin");
	assert.equal(entries[0].target_user_id, "target");
	// The grant is single use.
	assert.equal((await reset("target", { stepUpToken: token })).status, 401);
});

test("password reset of a passkey-only account is 409", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const response = await m.accountV1.PATCH(admin.call("PATCH", "/api/v1/admin/accounts/passkey", accountBody({ password: "brand-new-password", stepUpToken: await admin.stepUp("admin.password_reset", "passkey") })), ctx("passkey"));
	assert.equal(response.status, 409);
	assert.equal((await response.json()).code, "passkey_only_password");
});

test("recovery link: needs a step-up grant, writes the web audit entry, same as the web route", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const recover = (id, body) => m.recoveryV1.POST(admin.call("POST", `/api/v1/admin/accounts/${id}/recovery`, body), ctx(id));

	assert.equal((await recover("target", {})).status, 401);
	// The password in the body is not a proof natively: only a step-up grant is.
	assert.equal((await recover("target", { password: PASSWORD })).status, 401);
	assert.equal((await recover("target", { stepUpToken: await admin.stepUp("admin.password_reset", "target") })).status, 401);
	assert.equal((await recover("target", { stepUpToken: await admin.stepUp("admin.recovery_link", "member") })).status, 401);
	assert.equal(audits(f.sql, "auth.admin_recovery_created").length, 0);

	const response = await recover("target", { stepUpToken: await admin.stepUp("admin.recovery_link", "target") });
	assert.equal(response.status, 200);
	assert.equal(response.headers.get("Cache-Control"), "no-store");
	const body = await response.json();
	assert.equal(body.expiresInMinutes, 30);
	assert.match(body.link, /\/setup\/passkey\?token=/);
	const entries = audits(f.sql, "auth.admin_recovery_created");
	assert.equal(entries.length, 1);
	assert.deepEqual([entries[0].actor_user_id, entries[0].target_user_id], ["admin", "target"]);

	// The web route issues the same kind of link and audit entry.
	const session = await f.session("admin");
	const webResponse = await m.recoveryWeb.POST(web(session, "POST", "/api/accounts/victim/recovery", { password: PASSWORD }), ctx("victim"));
	assert.equal(webResponse.status, 200);
	assert.equal(audits(f.sql, "auth.admin_recovery_created").length, 2);
	assert.deepEqual(Object.keys(await webResponse.json()).sort(), Object.keys(body).sort());
});

test("soft delete with transfer, then restore", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	f.sql.prepare("INSERT INTO drive_items (id, owner_id, parent_id, kind, name, created_at, updated_at) VALUES ('f1', 'target', NULL, 'folder', 'Docs', 1, 1)").run();

	let response = await m.accountsV1.DELETE(admin.call("DELETE", "/api/v1/admin/accounts", { ids: ["target"], transferToId: "member" }));
	assert.equal(response.status, 200);
	assert.deepEqual(await response.json(), { ok: true, deleted: 1 });
	assert.deepEqual(first(f.sql, "SELECT disabled, deleted_at IS NOT NULL AS deleted FROM users WHERE id = 'target'"), { disabled: 1, deleted: 1 });
	assert.equal(first(f.sql, "SELECT owner_id FROM drive_items WHERE id = 'f1'").owner_id, "member", "the transfer ran");
	// Not yourself, not the primary admin, not twice; a missing selection is 400.
	assert.equal((await m.accountsV1.DELETE(admin.call("DELETE", "/api/v1/admin/accounts", { ids: ["admin"] }))).status, 400);
	assert.equal((await m.accountsV1.DELETE(admin.call("DELETE", "/api/v1/admin/accounts", { ids: ["target"] }))).status, 409);
	assert.equal((await m.accountsV1.DELETE(admin.call("DELETE", "/api/v1/admin/accounts", { ids: [] }))).status, 400);
	// A deleted account cannot be edited until it is restored.
	assert.equal((await m.accountV1.PATCH(admin.call("PATCH", "/api/v1/admin/accounts/target", accountBody()), ctx("target"))).status, 409);

	response = await m.restoreV1.POST(admin.call("POST", "/api/v1/admin/accounts/target/restore"), ctx("target"));
	assert.equal(response.status, 200);
	assert.deepEqual(first(f.sql, "SELECT disabled, deleted_at IS NULL AS live FROM users WHERE id = 'target'"), { disabled: 0, live: 1 });
	assert.equal((await m.restoreV1.POST(admin.call("POST", "/api/v1/admin/accounts/target/restore"), ctx("target"))).status, 409);
});

test("role demotion or lost rights of the acting admin: 403 on the next request", async (t) => {
	const f = await createFixture(t);
	const delegate = await f.admin("delegate");
	assert.equal((await m.accountsV1.GET(delegate.call("GET", "/api/v1/admin/accounts"))).status, 200);

	f.sql.prepare("UPDATE users SET can_manage_users = 0 WHERE id = 'delegate'").run();
	let response = await m.accountsV1.GET(delegate.call("GET", "/api/v1/admin/accounts"));
	assert.equal(response.status, 403);
	assert.deepEqual(await response.json(), { error: "Invalid admin token" });

	f.sql.prepare("UPDATE users SET can_manage_users = 1 WHERE id = 'delegate'").run();
	assert.equal((await m.accountsV1.GET(delegate.call("GET", "/api/v1/admin/accounts"))).status, 200);
	f.sql.prepare("UPDATE users SET role = 'user' WHERE id = 'delegate'").run();
	response = await m.accountsV1.GET(delegate.call("GET", "/api/v1/admin/accounts"));
	assert.equal(response.status, 403);
	response = await m.mailboxesV1.POST(delegate.call("POST", "/api/v1/admin/mailboxes", { domainId: "d1", localPart: "late" }));
	assert.equal(response.status, 403);
	assert.equal(first(f.sql, "SELECT count(*) AS n FROM mailboxes WHERE local_part = 'late'").n, 0);
});

test("share a mailbox: all four levels, stored like the web route, and removal", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const session = await f.session("admin");

	const native = await m.accessV1.POST(admin.call("POST", "/api/v1/admin/mailboxes/m-team1/access", { userId: "member", permission: "read_only" }), ctx("m-team1"));
	const webResponse = await m.accessWeb.POST(web(session, "POST", "/api/mailboxes/m-team2/access", { userId: "member", permission: "read_only" }), ctx("m-team2"));
	assert.equal(native.status, 200);
	assert.equal(webResponse.status, 200);
	const row = (mailbox) => first(f.sql, "SELECT user_id, permission, created_by_user_id FROM mailbox_access WHERE mailbox_id = ?", mailbox);
	assert.deepEqual(row("m-team1"), row("m-team2"));

	for (const permission of ["send_on_behalf", "send_as", "full_access", "read_only"]) {
		const response = await m.accessV1.POST(admin.call("POST", "/api/v1/admin/mailboxes/m-team1/access", { userId: "member", permission }), ctx("m-team1"));
		assert.equal(response.status, 200, permission);
		assert.equal(row("m-team1").permission, permission);
	}
	assert.equal((await m.accessV1.POST(admin.call("POST", "/api/v1/admin/mailboxes/m-team1/access", { userId: "member", permission: "owner" }), ctx("m-team1"))).status, 400);
	// Only accounts this admin created, never disabled ones.
	assert.equal((await m.accessV1.POST(admin.call("POST", "/api/v1/admin/mailboxes/m-team1/access", { userId: "admin", permission: "read_only" }), ctx("m-team1"))).status, 404);

	const list = await (await m.accessV1.GET(admin.call("GET", "/api/v1/admin/mailboxes/m-team1/access"), ctx("m-team1"))).json();
	const webList = await (await m.accessWeb.GET(web(session, "GET", "/api/mailboxes/m-team1/access"), ctx("m-team1"))).json();
	assert.deepEqual(list, webList);
	assert.deepEqual(list.members.map((member) => [member.userId, member.permission]), [["member", "read_only"]]);

	assert.equal((await m.accessV1.DELETE(admin.call("DELETE", "/api/v1/admin/mailboxes/m-team1/access"), ctx("m-team1"))).status, 400);
	assert.equal((await m.accessV1.DELETE(admin.call("DELETE", "/api/v1/admin/mailboxes/m-team1/access?userId=member"), ctx("m-team1"))).status, 200);
	assert.equal(row("m-team1"), undefined);
	// A personal mailbox is not a shared inbox.
	assert.equal((await m.accessV1.GET(admin.call("GET", "/api/v1/admin/mailboxes/m-work/access"), ctx("m-work"))).status, 404);
});

test("a delegated admin cannot share the primary admin's mailbox", async (t) => {
	const f = await createFixture(t);
	const delegate = await f.admin("delegate");
	const response = await m.accessV1.POST(delegate.call("POST", "/api/v1/admin/mailboxes/m-team1/access", { userId: "member", permission: "full_access" }), ctx("m-team1"));
	assert.equal(response.status, 404);
	assert.equal(first(f.sql, "SELECT count(*) AS n FROM mailbox_access").n, 0);
});

test("aliases: add, list, remove, stored like the web route", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const session = await f.session("admin");

	const native = await m.aliasesV1.POST(admin.call("POST", "/api/v1/admin/mailboxes/m-work/aliases", { domainId: "d1", localPart: "Sales" }), ctx("m-work"));
	const webResponse = await m.aliasesWeb.POST(web(session, "POST", "/api/mailboxes/m-work2/aliases", { domainId: "d1", localPart: "Support" }), ctx("m-work2"));
	assert.equal(native.status, 200);
	assert.equal(webResponse.status, 200);
	const stored = (mailbox) => first(f.sql, "SELECT domain_id, local_part FROM mailbox_aliases WHERE mailbox_id = ?", mailbox);
	assert.deepEqual(stored("m-work"), { domain_id: "d1", local_part: "sales" });
	assert.deepEqual(stored("m-work2"), { domain_id: "d1", local_part: "support" });
	assert.deepEqual(Object.keys((await native.json()).aliases[0]).sort(), Object.keys((await webResponse.json()).aliases[0]).sort());

	// Taken addresses are 409, bad input 400, unknown domain 404.
	assert.equal((await m.aliasesV1.POST(admin.call("POST", "/api/v1/admin/mailboxes/m-work/aliases", { domainId: "d1", localPart: "support" }), ctx("m-work"))).status, 409);
	assert.equal((await m.aliasesV1.POST(admin.call("POST", "/api/v1/admin/mailboxes/m-work/aliases", { domainId: "d1", localPart: "member" }), ctx("m-work"))).status, 409);
	assert.equal((await m.aliasesV1.POST(admin.call("POST", "/api/v1/admin/mailboxes/m-work/aliases", { localPart: "x" }), ctx("m-work"))).status, 400);
	assert.equal((await m.aliasesV1.POST(admin.call("POST", "/api/v1/admin/mailboxes/m-work/aliases", { domainId: "nope", localPart: "x" }), ctx("m-work"))).status, 404);

	const list = await (await m.aliasesV1.GET(admin.call("GET", "/api/v1/admin/mailboxes/m-work/aliases"), ctx("m-work"))).json();
	assert.equal(list.aliases.length, 1);
	assert.deepEqual(list.availableDomains, [{ id: "d1", hostname: "one.test" }]);
	assert.equal((await m.aliasesV1.DELETE(admin.call("DELETE", "/api/v1/admin/mailboxes/m-work/aliases"), ctx("m-work"))).status, 400);
	assert.equal((await m.aliasesV1.DELETE(admin.call("DELETE", `/api/v1/admin/mailboxes/m-work2/aliases?aliasId=${list.aliases[0].id}`), ctx("m-work2"))).status, 404, "an alias of another mailbox");
	const removed = await m.aliasesV1.DELETE(admin.call("DELETE", `/api/v1/admin/mailboxes/m-work/aliases?aliasId=${list.aliases[0].id}`), ctx("m-work"));
	assert.equal(removed.status, 200);
	assert.equal(first(f.sql, "SELECT count(*) AS n FROM mailbox_aliases WHERE mailbox_id = 'm-work'").n, 0);
});

test("mailboxes: create personal and shared, patch with limits, storage, delete", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");

	let response = await m.mailboxesV1.POST(admin.call("POST", "/api/v1/admin/mailboxes", { domainId: "d1", localPart: "Info", displayName: "Info", type: "shared" }));
	assert.equal(response.status, 200);
	const shared = await response.json();
	assert.equal(shared.address, "info@one.test");
	assert.deepEqual(first(f.sql, "SELECT user_id, type FROM mailboxes WHERE id = ?", shared.id), { user_id: "admin", type: "shared" });
	response = await m.mailboxesV1.POST(admin.call("POST", "/api/v1/admin/mailboxes", { domainId: "d1", localPart: "hr", ownerUserId: "member" }));
	assert.equal(response.status, 200);
	const personal = await response.json();
	assert.equal(first(f.sql, "SELECT user_id, type FROM mailboxes WHERE id = ?", personal.id).user_id, "member");
	assert.equal((await m.mailboxesV1.POST(admin.call("POST", "/api/v1/admin/mailboxes", { domainId: "d1", localPart: "info" }))).status, 409);
	assert.equal((await m.mailboxesV1.POST(admin.call("POST", "/api/v1/admin/mailboxes", { domainId: "d1", localPart: "x", ownerUserId: "otheradmin-nope" }))).status, 404);

	// Storage and send limits are admin-only fields of the same PATCH as the web.
	response = await m.mailboxV1.PATCH(admin.call("PATCH", `/api/v1/admin/mailboxes/${personal.id}`, { displayName: "HR", storageLimitGb: 2, dailySendLimit: 50 }), ctx(personal.id));
	assert.equal(response.status, 200);
	assert.deepEqual(first(f.sql, "SELECT display_name, storage_limit_bytes, daily_send_limit FROM mailboxes WHERE id = ?", personal.id), { display_name: "HR", storage_limit_bytes: 2 * 1024 ** 3, daily_send_limit: 50 });
	assert.equal((await m.mailboxV1.PATCH(admin.call("PATCH", `/api/v1/admin/mailboxes/${personal.id}`, { storageLimitGb: -1 }), ctx(personal.id))).status, 400);

	response = await m.storageV1.GET(admin.call("GET", `/api/v1/admin/mailboxes/${personal.id}/storage`), ctx(personal.id));
	assert.equal(response.status, 200);
	assert.equal(response.headers.get("Cache-Control"), "no-store");
	const storage = (await response.json()).storage;
	assert.equal(storage.canEditLimits, true);
	assert.equal(storage.limitBytes, 2 * 1024 ** 3);
	assert.equal(storage.dailySendLimit, 50);
	assert.equal((await m.storageV1.GET(admin.call("GET", "/api/v1/admin/mailboxes/nope/storage"), ctx("nope"))).status, 404);

	assert.equal((await m.mailboxV1.DELETE(admin.call("DELETE", `/api/v1/admin/mailboxes/${personal.id}`), ctx(personal.id))).status, 200);
	assert.equal(first(f.sql, "SELECT count(*) AS n FROM mailboxes WHERE id = ?", personal.id).n, 0);
	assert.equal((await m.mailboxV1.DELETE(admin.call("DELETE", "/api/v1/admin/mailboxes/nope"), ctx("nope"))).status, 404);
});

test("a delegated admin may edit a plain user's mailbox but not an admin's", async (t) => {
	const f = await createFixture(t);
	const delegate = await f.admin("delegate");
	f.sql.prepare("INSERT INTO mailboxes (id, user_id, domain_id, local_part, type, created_at) VALUES ('m-oa', 'otheradmin', 'd1', 'oa', 'personal', 1)").run();
	let response = await m.mailboxV1.PATCH(delegate.call("PATCH", "/api/v1/admin/mailboxes/m-work", { displayName: "By delegate" }), ctx("m-work"));
	assert.equal(response.status, 200);
	response = await m.mailboxV1.PATCH(delegate.call("PATCH", "/api/v1/admin/mailboxes/m-oa", { displayName: "Nope" }), ctx("m-oa"));
	assert.equal(response.status, 404);
	assert.equal(first(f.sql, "SELECT display_name FROM mailboxes WHERE id = 'm-oa'").display_name, null);
});

test("ownership: share a personal mailbox, give one away, primary mailbox is 409, audit entry written", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const own = (id, body) => m.ownershipV1.POST(admin.call("POST", `/api/v1/admin/mailboxes/${id}/ownership`, body), ctx(id));

	const info = await (await m.ownershipV1.GET(admin.call("GET", "/api/v1/admin/mailboxes/m-work/ownership"), ctx("m-work"))).json();
	assert.equal(info.type, "personal");
	assert.equal(info.ownerUserId, "member");
	assert.equal(info.canChange, true);
	assert.equal(info.isPrimary, false);

	// The primary mailbox of an account stays where it is.
	let response = await own("m-member", { type: "shared" });
	assert.equal(response.status, 409);
	assert.equal(first(f.sql, "SELECT type FROM mailboxes WHERE id = 'm-member'").type, "personal");

	// Personal to shared: the admin owns it, the previous owner keeps full access.
	response = await own("m-work", { type: "shared" });
	assert.equal(response.status, 200);
	assert.deepEqual(first(f.sql, "SELECT user_id, type FROM mailboxes WHERE id = 'm-work'"), { user_id: "admin", type: "shared" });
	assert.deepEqual(first(f.sql, "SELECT user_id, permission FROM mailbox_access WHERE mailbox_id = 'm-work'"), { user_id: "member", permission: "full_access" });
	// Shared to one person: sharing ends.
	response = await own("m-work", { type: "personal", ownerUserId: "target" });
	assert.equal(response.status, 200);
	assert.deepEqual(first(f.sql, "SELECT user_id, type FROM mailboxes WHERE id = 'm-work'"), { user_id: "target", type: "personal" });
	assert.equal(first(f.sql, "SELECT count(*) AS n FROM mailbox_access WHERE mailbox_id = 'm-work'").n, 0);
	// An owner who is not one of this admin's accounts is 404; a bad body is 400.
	assert.equal((await own("m-work", { type: "personal", ownerUserId: "ghost" })).status, 404);
	assert.equal((await own("m-work", { type: "family" })).status, 400);

	const entries = audits(f.sql, "mailbox.ownership_changed");
	assert.equal(entries.length, 2);
	assert.deepEqual(entries.map((entry) => [entry.actor_user_id, entry.target_user_id, entry.mailbox_id]), [["admin", "member", "m-work"], ["admin", "target", "m-work"]]);

	// The web route writes the same entry for the same change.
	const session = await f.session("admin");
	const webResponse = await m.ownershipWeb.POST(web(session, "POST", "/api/mailboxes/m-work2/ownership", { type: "shared" }), ctx("m-work2"));
	assert.equal(webResponse.status, 200);
	const webEntry = audits(f.sql, "mailbox.ownership_changed")[2];
	assert.deepEqual([webEntry.actor_user_id, webEntry.target_user_id, webEntry.mailbox_id], ["admin", "member", "m-work2"]);
	assert.deepEqual(JSON.parse(webEntry.metadata), { from: { type: "personal", ownerUserId: "member" }, to: { type: "shared" } });
});

test("account mailboxes and mailbox read: parity with the web, delegated admin limits", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const delegate = await f.admin("delegate");
	const session = await f.session("admin");

	const native = await m.accountMailboxesV1.GET(admin.call("GET", "/api/v1/admin/accounts/member/mailboxes"), ctx("member"));
	const webResponse = await m.accountMailboxesWeb.GET(web(session, "GET", "/api/accounts/member/mailboxes"), ctx("member"));
	assert.equal(native.status, 200);
	const list = await native.json();
	assert.deepEqual(list, await webResponse.json());
	assert.deepEqual(list.mailboxes.map((mailbox) => mailbox.localPart).sort(), ["member", "work", "work2"]);
	assert.equal((await m.accountMailboxesV1.GET(admin.call("GET", "/api/v1/admin/accounts/nobody/mailboxes"), ctx("nobody"))).status, 404);

	// A delegated admin sees the mailboxes of plain users and their own, not those of other admins or the primary admin.
	assert.equal((await m.accountMailboxesV1.GET(delegate.call("GET", "/api/v1/admin/accounts/member/mailboxes"), ctx("member"))).status, 200);
	assert.equal((await m.accountMailboxesV1.GET(delegate.call("GET", "/api/v1/admin/accounts/delegate/mailboxes"), ctx("delegate"))).status, 200);
	for (const id of ["otheradmin", "admin"]) {
		assert.equal((await m.accountMailboxesV1.GET(delegate.call("GET", `/api/v1/admin/accounts/${id}/mailboxes`), ctx(id))).status, 404, id);
	}

	const one = await m.mailboxV1.GET(admin.call("GET", "/api/v1/admin/mailboxes/m-work"), ctx("m-work"));
	const oneWeb = await m.mailboxWeb.GET(web(session, "GET", "/api/mailboxes/m-work"), ctx("m-work"));
	assert.equal(one.status, 200);
	assert.deepEqual(await one.json(), await oneWeb.json());
	assert.equal((await m.mailboxV1.GET(admin.call("GET", "/api/v1/admin/mailboxes/nope"), ctx("nope"))).status, 404);
	// A delegated admin reads a plain user's mailbox settings, not the primary admin's shared mailbox or another admin's.
	f.sql.prepare("INSERT INTO mailboxes (id, user_id, domain_id, local_part, type, created_at) VALUES ('m-oa', 'otheradmin', 'd1', 'oa', 'personal', 1)").run();
	assert.equal((await m.mailboxV1.GET(delegate.call("GET", "/api/v1/admin/mailboxes/m-work"), ctx("m-work"))).status, 200);
	assert.equal((await m.mailboxV1.GET(delegate.call("GET", "/api/v1/admin/mailboxes/m-oa"), ctx("m-oa"))).status, 404);
	assert.equal((await m.mailboxV1.GET(delegate.call("GET", "/api/v1/admin/mailboxes/m-team1"), ctx("m-team1"))).status, 404);
});

test("lists carry mailbox type, storage and limits, and account storage, from aggregate queries", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const insertMessage = f.sql.prepare("INSERT INTO messages (id, user_id, mailbox_id, direction, from_addr, to_addr, subject, text_body, status, size_bytes, created_at) VALUES (?, ?, ?, 'inbound', 'a@x.test', 'b@x.test', 's', 'b', 'received', ?, 1)");
	insertMessage.run("e1", "member", "m-work", 100);
	insertMessage.run("e2", "member", "m-work", 50);
	insertMessage.run("e3", "member", "m-member", 30);
	insertMessage.run("e4", "admin", "m-team1", 70);
	// A message that was never measured counts as 0.
	f.sql.prepare("INSERT INTO messages (id, user_id, mailbox_id, direction, from_addr, to_addr, subject, text_body, status, created_at) VALUES ('e5', 'member', 'm-member', 'inbound', 'a@x.test', 'b@x.test', 's', 'b', 'received', 1)").run();
	f.sql.prepare("INSERT INTO drive_items (id, owner_id, kind, name, size, created_at, updated_at) VALUES ('f1', 'member', 'file', 'a.txt', 20, 1, 1)").run();
	f.sql.prepare("UPDATE mailboxes SET storage_limit_bytes = 1000, daily_send_limit = 5 WHERE id = 'm-work'").run();
	f.sql.prepare("UPDATE mailboxes SET storage_limit_bytes = 0 WHERE id = 'm-team1'").run();
	const mailboxesOf = async (id) => {
		const response = await m.accountMailboxesV1.GET(admin.call("GET", `/api/v1/admin/accounts/${id}/mailboxes`), ctx(id));
		assert.equal(response.status, 200);
		return Object.fromEntries((await response.json()).mailboxes.map((mailbox) => [mailbox.id, mailbox]));
	};

	// No default limits: a mailbox without its own limits is unlimited, and one without mail has used 0.
	let member = await mailboxesOf("member");
	assert.deepEqual(
		["m-member", "m-work", "m-work2"].map((id) => [member[id].type, member[id].storageUsedBytes, member[id].storageLimitBytes, member[id].dailySendLimit]),
		[["personal", 30, null, null], ["personal", 150, 1000, 5], ["personal", 0, null, null]],
	);
	assert.deepEqual(Object.keys(member["m-work"]).sort(), ["dailySendLimit", "displayName", "domainId", "hostname", "id", "localPart", "storageLimitBytes", "storageUsedBytes", "type"]);
	// The shared mailbox is listed under the account that owns it; a stored 0 is an explicit "unlimited".
	const owner = await mailboxesOf("admin");
	assert.deepEqual([owner["m-team1"].type, owner["m-team1"].storageUsedBytes, owner["m-team1"].storageLimitBytes, owner["m-team1"].dailySendLimit], ["shared", 70, null, null]);
	assert.equal(owner["m-team2"].type, "shared");

	// The admin defaults apply to mailboxes without their own value; the mailbox's own value wins.
	f.sql.prepare("UPDATE app_settings SET default_mailbox_storage_limit_bytes = 5000, default_mailbox_daily_send_limit = 20 WHERE id = 'default'").run();
	member = await mailboxesOf("member");
	assert.deepEqual(
		["m-member", "m-work", "m-work2"].map((id) => [member[id].storageLimitBytes, member[id].dailySendLimit]),
		[[5000, 20], [1000, 5], [5000, 20]],
	);
	assert.equal((await mailboxesOf("admin"))["m-team1"].storageLimitBytes, null);

	// Account list: mail plus Drive bytes per account (member: 30 + 150 + 20), 0 for an account without any.
	const list = await (await m.accountsV1.GET(admin.call("GET", "/api/v1/admin/accounts"))).json();
	const stored = Object.fromEntries(list.accounts.map((account) => [account.id, account.storageUsedBytes]));
	assert.deepEqual([stored.member, stored.admin, stored.target], [200, 70, 0]);
	assert.ok(list.accounts.every((account) => !("storageLimitBytes" in account)));
});
