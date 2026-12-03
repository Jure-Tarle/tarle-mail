import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-native-auth-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

await build({
	stdin: {
		contents: `
			export { generateApiKey } from "./src/lib/api-keys.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { authenticateNativeRequest, rejectAdminToken } from "./src/lib/api/native-auth.ts";
			export { NATIVE_SCOPES } from "./src/lib/api/scopes.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "native-auth-entry.ts",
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
			name: "next-server-stub",
			setup(builder) {
				builder.onResolve({ filter: /^next\/server$/ }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, () => ({ contents: "export const NextResponse = { json: (data, init) => Response.json(data, init) };", loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const { generateApiKey, clearApiKeyVerificationCache, authenticateNativeRequest, rejectAdminToken, NATIVE_SCOPES, SqliteDatabase, applyMigrations } = await import(
	pathToFileURL(join(outDir, "entry.mjs")).href
);

async function createFixture(t) {
	clearApiKeyVerificationCache();
	const database = new SqliteDatabase(":memory:");
	t.after(() => {
		database.db.close();
		clearApiKeyVerificationCache();
	});
	await applyMigrations(database, join(root, "drizzle/migrations"));
	const insertUser = database.db.prepare("INSERT INTO users (id, email, name, password_hash, role, disabled, created_at) VALUES (?, ?, ?, 'x', ?, ?, 1)");
	insertUser.run("admin", "admin@one.test", "Admin", "admin", 0);
	insertUser.run("member", "member@one.test", "Member", "user", 0);
	return { database, env: { DB: database } };
}

async function insertKey(database, { id, userId = "member", scopes, mailboxScopeEnabled = 0 }) {
	const issued = await generateApiKey();
	database.db
		.prepare("INSERT INTO api_keys (id, user_id, name, prefix, key_hash, key_sha256, kind, scopes, mailbox_scope_enabled, created_at) VALUES (?, ?, 'key', ?, ?, ?, 'device', ?, ?, 1)")
		.run(id, userId, issued.prefix, issued.hash, issued.sha256, JSON.stringify(scopes), mailboxScopeEnabled);
	return issued.fullKey;
}

function request(secret, headers = {}) {
	return new Request("https://mail.example/api/v1/ping", { headers: { ...(secret ? { Authorization: `Bearer ${secret}` } : {}), ...headers } });
}

async function rejected(result, status, error) {
	assert.ok(result instanceof Response, "expected an error response");
	assert.equal(result.status, status);
	assert.deepEqual(await result.json(), { error });
}

test("NATIVE_SCOPES lists the native scopes", () => {
	assert.deepEqual([...NATIVE_SCOPES], ["mail:extras", "settings", "contacts", "drive", "agent", "admin:users", "admin:domains", "admin:system"]);
});

test("a missing or malformed Authorization header is a 401", async (t) => {
	const { env } = await createFixture(t);
	await rejected(await authenticateNativeRequest(env, request(null), "settings"), 401, "Unauthorized");
	await rejected(await authenticateNativeRequest(env, new Request("https://mail.example/api/v1/ping", { headers: { Authorization: "Token abc" } }), "settings"), 401, "Unauthorized");
});

test("an unknown key is a 401", async (t) => {
	const { database, env } = await createFixture(t);
	await insertKey(database, { id: "k1", scopes: ["settings"] });
	await rejected(await authenticateNativeRequest(env, request("ep_not-a-real-key"), "settings"), 401, "Unauthorized");
});

test("a revoked key stops working on the next request", async (t) => {
	const { database, env } = await createFixture(t);
	const secret = await insertKey(database, { id: "k1", scopes: ["settings"] });
	const ok = await authenticateNativeRequest(env, request(secret), "settings");
	assert.equal(ok.key.keyId, "k1");
	database.db.prepare("DELETE FROM api_keys WHERE id = 'k1'").run();
	await rejected(await authenticateNativeRequest(env, request(secret), "settings"), 401, "Unauthorized");
});

test("a disabled user is a 401", async (t) => {
	const { database, env } = await createFixture(t);
	const secret = await insertKey(database, { id: "k1", scopes: ["settings"] });
	database.db.prepare("UPDATE users SET disabled = 1 WHERE id = 'member'").run();
	await rejected(await authenticateNativeRequest(env, request(secret), "settings"), 401, "Unauthorized");
});

test("a key without the scope is a 403, the wildcard scope passes, Basic auth works", async (t) => {
	const { database, env } = await createFixture(t);
	const secret = await insertKey(database, { id: "k1", scopes: ["contacts"] });
	await rejected(await authenticateNativeRequest(env, request(secret), "settings"), 403, "Forbidden");
	const allowed = await authenticateNativeRequest(env, request(secret), "contacts");
	assert.equal(allowed.user.id, "member");
	assert.equal(allowed.mailboxIds, null);
	const wildcard = await insertKey(database, { id: "k2", scopes: ["*"] });
	assert.equal((await authenticateNativeRequest(env, request(wildcard), "drive")).key.keyId, "k2");
	const basic = Buffer.from(`app:${secret}`).toString("base64");
	const viaBasic = await authenticateNativeRequest(env, new Request("https://mail.example/api/v1/ping", { headers: { Authorization: `Basic ${basic}` } }), "contacts");
	assert.equal(viaBasic.key.keyId, "k1");
});

test("an admin scope on a non-admin user is a 403 even with an accepted admin token", async (t) => {
	const { database, env } = await createFixture(t);
	const secret = await insertKey(database, { id: "k1", scopes: ["admin:users"] });
	let verifierCalled = false;
	const verifier = async () => {
		verifierCalled = true;
		return true;
	};
	await rejected(await authenticateNativeRequest(env, request(secret, { "X-Tarle-Admin-Token": "tok" }), "admin:users", verifier), 403, "Forbidden");
	assert.equal(verifierCalled, false);
});

test("an admin scope needs an admin token the verifier accepts", async (t) => {
	const { database, env } = await createFixture(t);
	const secret = await insertKey(database, { id: "k1", userId: "admin", scopes: ["admin:users"] });
	await rejected(await authenticateNativeRequest(env, request(secret), "admin:users"), 403, "Admin token required");
	await rejected(await authenticateNativeRequest(env, request(secret, { "X-Tarle-Admin-Token": "tok" }), "admin:users"), 403, "Invalid admin token");
	await rejected(await authenticateNativeRequest(env, request(secret, { "X-Tarle-Admin-Token": "tok" }), "admin:users", rejectAdminToken), 403, "Invalid admin token");
	const seen = [];
	const accept = async (_env, token, context) => {
		seen.push({ token, ...context });
		return token === "good";
	};
	await rejected(await authenticateNativeRequest(env, request(secret, { "X-Tarle-Admin-Token": "bad" }), "admin:users", accept), 403, "Invalid admin token");
	const ok = await authenticateNativeRequest(env, request(secret, { "X-Tarle-Admin-Token": "good" }), "admin:users", accept);
	assert.equal(ok.user.id, "admin");
	assert.deepEqual(seen.at(-1), { token: "good", userId: "admin", keyId: "k1", scope: "admin:users" });
});

test("a mailbox-restricted key returns its mailbox ids", async (t) => {
	const { database, env } = await createFixture(t);
	database.db.prepare("INSERT INTO domains (id, user_id, hostname, zone_id, status, created_at) VALUES ('d1', 'admin', 'one.test', 'manual', 'active', 1)").run();
	for (const id of ["m1", "m2"]) {
		database.db.prepare("INSERT INTO mailboxes (id, user_id, domain_id, local_part, created_at) VALUES (?, 'member', 'd1', ?, 1)").run(id, id);
	}
	const restricted = await insertKey(database, { id: "k1", scopes: ["mail:extras"], mailboxScopeEnabled: 1 });
	database.db.prepare("INSERT INTO mcp_key_mailboxes (key_id, mailbox_id) VALUES ('k1', 'm2')").run();
	const open = await insertKey(database, { id: "k2", scopes: ["mail:extras"] });
	const result = await authenticateNativeRequest(env, request(restricted), "mail:extras");
	assert.deepEqual(result.mailboxIds, ["m2"]);
	assert.deepEqual((await authenticateNativeRequest(env, request(open), "mail:extras")).mailboxIds, null);
});
