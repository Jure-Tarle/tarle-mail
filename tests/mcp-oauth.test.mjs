import assert from "node:assert/strict";
import { createHash, randomBytes } from "node:crypto";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-mcp-oauth-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The OAuth routes, the MCP authentication and the session lookup run for real against an in-memory SQLite
// database. Only the environment lookup and the cookie jar are stubbed.
await build({
	stdin: {
		contents: `
			export * as register from "./src/app/oauth/register/route.ts";
			export * as token from "./src/app/oauth/token/route.ts";
			export * as consent from "./src/app/api/oauth/authorize/route.ts";
			export * as resourceMetadata from "./src/app/.well-known/oauth-protected-resource/route.ts";
			export * as serverMetadata from "./src/app/.well-known/oauth-authorization-server/route.ts";
			export { authenticateMcpRequest } from "./src/lib/mcp/auth.ts";
			export { pruneOAuthState } from "./src/lib/mcp/oauth.ts";
			export { createSession } from "./src/lib/auth/session.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "mcp-oauth-entry.ts",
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
					"next/headers": "export async function cookies() { return { get: () => (globalThis.oauthCookie ? { value: globalThis.oauthCookie } : undefined) }; }",
					"@/lib/cloudflare": "export function getEnv() { return globalThis.oauthEnv; }",
				};
				builder.onResolve({ filter: /^(next\/server|next\/headers|@\/lib\/cloudflare)$/ }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({ contents: stubs[args.path], loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const m = await import(pathToFileURL(join(outDir, "entry.mjs")).href);
const ORIGIN = "https://mail.example";
const CALLBACK = "https://claude.ai/api/mcp/auth_callback";

async function fixture(t) {
	m.clearApiKeyVerificationCache();
	const database = new m.SqliteDatabase(":memory:");
	const env = { DB: database, APP_URL: ORIGIN };
	globalThis.oauthEnv = env;
	t.after(() => {
		database.db.close();
		m.clearApiKeyVerificationCache();
		delete globalThis.oauthEnv;
		delete globalThis.oauthCookie;
	});
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	database.db.exec(`
		INSERT INTO users (id, email, password_hash, name, role, is_primary_admin, created_at) VALUES
			('alice', 'alice@one.test', 'hash', 'Alice', 'user', 0, 1),
			('bob', 'bob@one.test', 'hash', 'Bob', 'user', 0, 1);
		INSERT INTO domains (id, user_id, hostname, zone_id, status, created_at) VALUES ('one', 'alice', 'one.test', 'zone-one', 'active', 1);
		INSERT INTO mailboxes (id, user_id, domain_id, local_part, created_at) VALUES ('mb-alice', 'alice', 'one', 'alice', 1), ('mb-bob', 'bob', 'one', 'bob', 1);
	`);
	return {
		sql: database.db,
		env,
		async signIn(userId) {
			globalThis.oauthCookie = await m.createSession(env, userId);
		},
	};
}

function pkce() {
	const verifier = randomBytes(32).toString("base64url");
	return { verifier, challenge: createHash("sha256").update(verifier).digest("base64url") };
}

async function registerClient(redirectUris = [CALLBACK], extra = {}) {
	const response = await m.register.POST(new Request(`${ORIGIN}/oauth/register`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ client_name: "Claude", redirect_uris: redirectUris, ...extra }) }));
	return { status: response.status, body: await response.json() };
}

function authorizeParams(clientId, challenge, overrides = {}) {
	return { response_type: "code", client_id: clientId, redirect_uri: CALLBACK, code_challenge: challenge, code_challenge_method: "S256", state: "xyz", resource: `${ORIGIN}/mcp`, scope: "mcp:read", ...overrides };
}

function decide(body, headers = { "Sec-Fetch-Site": "same-origin" }) {
	return m.consent.POST(new Request(`${ORIGIN}/api/oauth/authorize`, { method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify(body) }));
}

function tokenRequest(fields) {
	return m.token.POST(new Request(`${ORIGIN}/oauth/token`, { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: new URLSearchParams(fields).toString() }));
}

const mcpPrincipal = (env, secret) => m.authenticateMcpRequest(env, new Request(`${ORIGIN}/mcp`, { method: "POST", headers: { Authorization: `Bearer ${secret}` } }));

/** Registers a client, consents as Alice and returns the code with its verifier. */
async function grantCode(f, grant = { scopes: ["mcp:read", "mcp:draft"], mailboxIds: ["mb-alice"] }) {
	const { body: client } = await registerClient();
	const { verifier, challenge } = pkce();
	await f.signIn("alice");
	const response = await decide({ params: authorizeParams(client.client_id, challenge), decision: "allow", ...grant });
	assert.equal(response.status, 200);
	const redirect = new URL((await response.json()).redirect);
	return { clientId: client.client_id, verifier, redirect, code: redirect.searchParams.get("code") };
}

test("metadata names the MCP resource, the endpoints, PKCE S256 and public clients", async (t) => {
	await fixture(t);
	const resource = await (await m.resourceMetadata.GET(new Request(`${ORIGIN}/.well-known/oauth-protected-resource`))).json();
	assert.equal(resource.resource, `${ORIGIN}/mcp`);
	assert.deepEqual(resource.authorization_servers, [ORIGIN]);
	const server = await (await m.serverMetadata.GET(new Request(`${ORIGIN}/.well-known/oauth-authorization-server`))).json();
	assert.equal(server.authorization_endpoint, `${ORIGIN}/oauth/authorize`);
	assert.equal(server.token_endpoint, `${ORIGIN}/oauth/token`);
	assert.equal(server.registration_endpoint, `${ORIGIN}/oauth/register`);
	assert.deepEqual(server.code_challenge_methods_supported, ["S256"]);
	assert.deepEqual(server.token_endpoint_auth_methods_supported, ["none"]);
});

test("registration accepts https and loopback redirects and refuses everything else", async (t) => {
	await fixture(t);
	const ok = await registerClient([CALLBACK, "http://localhost:54321/callback", "http://127.0.0.1:8080/cb"]);
	assert.equal(ok.status, 201);
	assert.match(ok.body.client_id, /^mcpc_/);
	assert.equal(ok.body.token_endpoint_auth_method, "none");
	for (const bad of [["http://evil.example/cb"], ["javascript:alert(1)"], ["https://claude.ai/cb#frag"], ["https://user:pw@claude.ai/cb"], []]) {
		const response = await registerClient(bad);
		assert.equal(response.status, 400, `accepted ${JSON.stringify(bad)}`);
	}
	assert.equal((await registerClient([CALLBACK], { token_endpoint_auth_method: "client_secret_basic" })).status, 400);
});

test("a consented code becomes tokens that authenticate as an MCP key with the chosen scopes and mailboxes", async (t) => {
	const f = await fixture(t);
	const { clientId, verifier, redirect, code } = await grantCode(f);
	assert.equal(`${redirect.origin}${redirect.pathname}`, CALLBACK);
	assert.equal(redirect.searchParams.get("state"), "xyz");
	assert.match(code, /^tmc_/);
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM api_keys").get().n, 0, "a key exists before the code was exchanged");

	const response = await tokenRequest({ grant_type: "authorization_code", code, client_id: clientId, redirect_uri: CALLBACK, code_verifier: verifier });
	assert.equal(response.status, 200);
	const tokens = await response.json();
	assert.equal(tokens.token_type, "Bearer");
	assert.equal(tokens.expires_in, 3600);
	assert.match(tokens.access_token, /^tma_/);
	assert.match(tokens.refresh_token, /^tmr_/);
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM oauth_tokens WHERE token_hash = ?").get(tokens.access_token).n, 0, "the token is stored in plain text");

	const principal = await mcpPrincipal(f.env, tokens.access_token);
	assert.ok(principal, "the access token does not authenticate");
	assert.equal(principal.user.id, "alice");
	assert.deepEqual(principal.scopes, ["mcp:read", "mcp:draft"]);
	assert.deepEqual(principal.mailboxIds, ["mb-alice"]);
	const key = f.sql.prepare("SELECT kind, name, user_id FROM api_keys WHERE id = ?").get(principal.keyId);
	assert.deepEqual({ ...key }, { kind: "mcp", name: "Claude", user_id: "alice" });

	const replay = await tokenRequest({ grant_type: "authorization_code", code, client_id: clientId, redirect_uri: CALLBACK, code_verifier: verifier });
	assert.equal(replay.status, 400);
	assert.equal((await replay.json()).error, "invalid_grant");
});

test("the token exchange needs the right verifier, client and redirect URI", async (t) => {
	const f = await fixture(t);
	for (const wrong of [{ code_verifier: pkce().verifier }, { client_id: "mcpc_other" }, { redirect_uri: "https://claude.ai/other" }]) {
		const { clientId, verifier, code } = await grantCode(f);
		const response = await tokenRequest({ grant_type: "authorization_code", code, client_id: clientId, redirect_uri: CALLBACK, code_verifier: verifier, ...wrong });
		assert.equal(response.status, 400, JSON.stringify(wrong));
		assert.equal((await response.json()).error, "invalid_grant");
	}
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM api_keys").get().n, 0);
	const expired = await grantCode(f);
	f.sql.prepare("UPDATE oauth_codes SET expires_at = 1").run();
	const late = await tokenRequest({ grant_type: "authorization_code", code: expired.code, client_id: expired.clientId, redirect_uri: CALLBACK, code_verifier: expired.verifier });
	assert.equal((await late.json()).error, "invalid_grant");
});

test("consent needs the signed-in browser session from the same origin", async (t) => {
	const f = await fixture(t);
	const { body: client } = await registerClient();
	const body = { params: authorizeParams(client.client_id, pkce().challenge), decision: "allow", scopes: ["mcp:read"], mailboxIds: ["mb-alice"] };
	assert.equal((await decide(body)).status, 401);
	await f.signIn("alice");
	assert.equal((await decide(body, { "Sec-Fetch-Site": "cross-site" })).status, 403);
	// A session token sent as a bearer header (scripts, the native apps) cannot approve: only the browser page can.
	assert.equal((await decide(body, { "Sec-Fetch-Site": "same-origin", Authorization: `Bearer ${globalThis.oauthCookie}` })).status, 403);
	assert.equal((await decide(body)).status, 200);
});

test("consent cannot grant another user's mailbox, admin scopes or an unregistered redirect", async (t) => {
	const f = await fixture(t);
	const { body: client } = await registerClient();
	await f.signIn("alice");
	const params = authorizeParams(client.client_id, pkce().challenge);
	let response = await decide({ params, decision: "allow", scopes: ["mcp:read"], mailboxIds: ["mb-bob"] });
	assert.equal(response.status, 403);
	response = await decide({ params, decision: "allow", scopes: ["mcp:read", "admin:domains"], mailboxIds: ["mb-alice"] });
	assert.equal(response.status, 400);
	response = await decide({ params, decision: "allow", scopes: ["mcp:read"], mailboxIds: [] });
	assert.equal(response.status, 400, "mail permissions without a mailbox");
	response = await decide({ params: { ...params, redirect_uri: "https://evil.example/cb" }, decision: "allow", scopes: ["mcp:read"], mailboxIds: ["mb-alice"] });
	assert.equal(response.status, 400);
	assert.equal((await response.json()).redirect, undefined, "an unregistered redirect URI was used");
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM oauth_codes").get().n, 0);
});

test("deny, a missing PKCE challenge and a foreign resource go back to the client as errors", async (t) => {
	const f = await fixture(t);
	const { body: client } = await registerClient();
	await f.signIn("alice");
	const challenge = pkce().challenge;
	const cases = [
		[{ params: authorizeParams(client.client_id, challenge), decision: "deny" }, "access_denied"],
		[{ params: authorizeParams(client.client_id, ""), decision: "allow", scopes: ["mcp:read"], mailboxIds: ["mb-alice"] }, "invalid_request"],
		[{ params: authorizeParams(client.client_id, challenge, { code_challenge_method: "plain" }), decision: "allow", scopes: ["mcp:read"], mailboxIds: ["mb-alice"] }, "invalid_request"],
		[{ params: authorizeParams(client.client_id, challenge, { resource: "https://other.example/mcp" }), decision: "allow", scopes: ["mcp:read"], mailboxIds: ["mb-alice"] }, "invalid_target"],
	];
	for (const [body, error] of cases) {
		const redirect = new URL((await (await decide(body)).json()).redirect);
		assert.equal(redirect.searchParams.get("error"), error);
		assert.equal(redirect.searchParams.get("state"), "xyz");
		assert.equal(redirect.searchParams.get("code"), null);
	}
});

test("refresh rotates the tokens, and revoking the key in settings ends the access", async (t) => {
	const f = await fixture(t);
	const { clientId, verifier, code } = await grantCode(f);
	const first = await (await tokenRequest({ grant_type: "authorization_code", code, client_id: clientId, redirect_uri: CALLBACK, code_verifier: verifier })).json();

	const refreshed = await tokenRequest({ grant_type: "refresh_token", refresh_token: first.refresh_token, client_id: clientId });
	assert.equal(refreshed.status, 200);
	const second = await refreshed.json();
	assert.notEqual(second.access_token, first.access_token);
	assert.ok(await mcpPrincipal(f.env, second.access_token));
	const reused = await tokenRequest({ grant_type: "refresh_token", refresh_token: first.refresh_token, client_id: clientId });
	assert.equal((await reused.json()).error, "invalid_grant", "a spent refresh token worked again");
	const otherClient = await tokenRequest({ grant_type: "refresh_token", refresh_token: second.refresh_token, client_id: "mcpc_other" });
	assert.equal((await otherClient.json()).error, "invalid_grant");

	// Presenting the spent first refresh token above was a replay: the whole grant is gone now.
	const afterReplay = await tokenRequest({ grant_type: "refresh_token", refresh_token: second.refresh_token, client_id: clientId });
	assert.equal((await afterReplay.json()).error, "invalid_grant", "a replayed refresh token did not end the grant");
	assert.equal(await mcpPrincipal(f.env, second.access_token), null, "a replayed refresh token left the access token working");
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM api_keys").get().n, 1, "the key itself stays listed for the user");
});

test("an access token expires and revoking the key in settings ends the access", async (t) => {
	const f = await fixture(t);
	const { clientId, verifier, code } = await grantCode(f);
	const first = await (await tokenRequest({ grant_type: "authorization_code", code, client_id: clientId, redirect_uri: CALLBACK, code_verifier: verifier })).json();
	const second = await (await tokenRequest({ grant_type: "refresh_token", refresh_token: first.refresh_token, client_id: clientId })).json();
	assert.ok(await mcpPrincipal(f.env, second.access_token));

	f.sql.prepare("UPDATE oauth_tokens SET expires_at = 1 WHERE kind = 'access'").run();
	assert.equal(await mcpPrincipal(f.env, second.access_token), null, "an expired access token worked");

	f.sql.prepare("DELETE FROM api_keys").run();
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM oauth_tokens").get().n, 0, "revoking the key left its tokens");
	const afterRevoke = await tokenRequest({ grant_type: "refresh_token", refresh_token: second.refresh_token, client_id: clientId });
	assert.equal((await afterRevoke.json()).error, "invalid_grant");
});

test("the token endpoint takes only form bodies and known grant types", async (t) => {
	await fixture(t);
	const json = await m.token.POST(new Request(`${ORIGIN}/oauth/token`, { method: "POST", headers: { "Content-Type": "application/json" }, body: "{}" }));
	assert.equal((await json.json()).error, "invalid_request");
	assert.equal((await (await tokenRequest({ grant_type: "client_credentials" })).json()).error, "unsupported_grant_type");
	assert.equal((await (await tokenRequest({ grant_type: "authorization_code", code: "tmc_nope" })).json()).error, "invalid_grant");
});

test("the daily cleanup drops unused registrations and spent or expired codes and tokens, never a live grant", async (t) => {
	const f = await fixture(t);
	const { clientId: liveClient, verifier, code } = await grantCode(f);
	const tokens = await (await tokenRequest({ grant_type: "authorization_code", code, client_id: liveClient, redirect_uri: CALLBACK, code_verifier: verifier })).json();
	await grantCode(f); // a second client with a pending code that expires unused
	const { body: unused } = await registerClient();
	const { body: fresh } = await registerClient();
	const now = new Date();
	const twoDaysAgo = Math.floor((now.getTime() - 2 * 86_400_000) / 1000);
	f.sql.prepare("UPDATE oauth_clients SET created_at = ? WHERE id != ?").run(twoDaysAgo, fresh.client_id);
	f.sql.prepare("UPDATE oauth_codes SET expires_at = 1").run();

	await m.pruneOAuthState(f.env, now);

	const clients = f.sql.prepare("SELECT id FROM oauth_clients").all().map((row) => row.id).sort();
	assert.deepEqual(clients, [liveClient, fresh.client_id].sort(), "unused old registrations stay forever");
	assert.ok(!clients.includes(unused.client_id));
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM oauth_codes").get().n, 0, "expired codes are kept");
	assert.ok(await mcpPrincipal(f.env, tokens.access_token), "the cleanup broke a live grant");
});
