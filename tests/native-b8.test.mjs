import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-native-b8-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The v1 admin routes and the web routes they share handlers with run for real against an in-memory
// SQLite database, with the real admin token flow (B2). Only the environment lookup is stubbed, and
// Cloudflare is a fetch mock that refuses every other host.
await build({
	stdin: {
		contents: `
			export * as domainsV1 from "./src/app/api/v1/admin/domains/route.ts";
			export * as checkV1 from "./src/app/api/v1/admin/domains/check/route.ts";
			export * as domainV1 from "./src/app/api/v1/admin/domains/[id]/route.ts";
			export * as dnsV1 from "./src/app/api/v1/admin/domains/[id]/dns/route.ts";
			export * as healthV1 from "./src/app/api/v1/admin/domains/[id]/health/route.ts";
			export * as sendingV1 from "./src/app/api/v1/admin/domains/[id]/sending/route.ts";
			export * as receivingV1 from "./src/app/api/v1/admin/domains/[id]/receiving/route.ts";
			export * as receivingSetupV1 from "./src/app/api/v1/admin/domains/[id]/receiving/[provider]/route.ts";
			export * as fallbackV1 from "./src/app/api/v1/admin/domains/[id]/fallback/route.ts";
			export * as trackingV1 from "./src/app/api/v1/admin/domains/[id]/tracking/route.ts";
			export * as bimiV1 from "./src/app/api/v1/admin/domains/[id]/bimi/route.ts";
			export * as rulesV1 from "./src/app/api/v1/admin/routing-rules/route.ts";
			export * as ruleV1 from "./src/app/api/v1/admin/routing-rules/[id]/route.ts";
			export * as domainsWeb from "./src/app/api/domains/route.ts";
			export * as checkWeb from "./src/app/api/domains/check/route.ts";
			export * as domainWeb from "./src/app/api/domains/[id]/route.ts";
			export * as rulesWeb from "./src/app/api/routing-rules/domain/route.ts";
			export * as ruleWeb from "./src/app/api/routing-rules/domain/[id]/route.ts";
			export * as adminSession from "./src/app/api/v1/me/admin-session/route.ts";
			export { createDeviceKey } from "./src/lib/auth/device-keys.ts";
			export { createSession } from "./src/lib/auth/session.ts";
			export { hashPassword } from "./src/lib/auth/password.ts";
			export { generateTotpSecret, totp } from "./src/lib/auth/totp.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "native-b8-entry.ts",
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
					"@/lib/cloudflare": "export function getEnv() { return globalThis.nativeB8Env; }",
				};
				builder.onResolve({ filter: /^(next\/server|@\/lib\/cloudflare)$/ }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({ contents: stubs[args.path], loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const m = await import(pathToFileURL(join(outDir, "entry.mjs")).href);
const ctx = (id, provider) => ({ params: Promise.resolve({ id, provider }) });

const PASSWORD = "correct horse battery";
const PASSWORD_HASH = m.hashPassword(PASSWORD);
const TOTP_SECRET = m.generateTotpSecret();

/** Cloudflare as a fetch mock: `handlers` maps "METHOD /path" prefixes to answers; anything else fails the test. */
function mockCloudflare(t, handlers = {}) {
	const calls = [];
	t.mock.method(globalThis, "fetch", async (url, init = {}) => {
		const parsed = new URL(url);
		if (parsed.origin !== "https://api.cloudflare.com") return Response.json({ Status: 2, Answer: [] });
		const path = parsed.pathname.replace("/client/v4", "") + parsed.search;
		const key = `${init.method ?? "GET"} ${path}`;
		calls.push(key);
		const hit = Object.entries(handlers).find(([prefix]) => key.startsWith(prefix));
		assert.ok(hit, `unexpected Cloudflare call ${key}`);
		const [status, result, errors] = typeof hit[1] === "function" ? hit[1](init) : hit[1];
		return Response.json({ success: status < 400, result, errors: errors ?? [] }, { status });
	});
	return calls;
}

async function createFixture(t, { cloudflare = false } = {}) {
	m.clearApiKeyVerificationCache();
	const database = new m.SqliteDatabase(":memory:");
	const objects = new Map();
	const BUCKET = {
		head: async (key) => (objects.has(key) ? { key } : null),
		get: async (key) => (objects.has(key) ? { text: async () => objects.get(key) } : null),
		put: async (key, value) => void objects.set(key, value),
		delete: async (key) => void objects.delete(key),
	};
	const env = { DB: database, BUCKET, LOGIN_RATE_LIMIT: { limit: async () => ({ success: true }) }, ...(cloudflare ? { CLOUDFLARE_TOKEN: "test-token" } : {}) };
	globalThis.nativeB8Env = env;
	t.after(() => {
		database.db.close();
		m.clearApiKeyVerificationCache();
		delete globalThis.nativeB8Env;
	});
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	const sql = database.db;
	const insertUser = sql.prepare(
		"INSERT INTO users (id, email, name, password_hash, role, is_primary_admin, can_manage_users, can_manage_domains, totp_secret, totp_enabled, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 1)",
	);
	// id, role, primary, canManageUsers, canManageDomains
	for (const [id, role, primary, manageUsers, manageDomains] of [
		["domains", "admin", 0, 0, 1],
		["delegate", "admin", 0, 1, 0],
		["member", "user", 0, 0, 0],
	]) {
		insertUser.run(id, `${id}@one.test`, id, PASSWORD_HASH, role, primary, manageUsers, manageDomains, TOTP_SECRET);
	}
	const insertDomain = sql.prepare("INSERT INTO domains (id, user_id, hostname, zone_id, status, created_at) VALUES (?, ?, ?, ?, 'active', 1)");
	insertDomain.run("d-real", "domains", "real.test", "z1");
	insertDomain.run("d-manual", "domains", "manual.test", "manual");
	insertDomain.run("d-foreign", "delegate", "foreign.test", "manual");
	sql.prepare("INSERT INTO mailboxes (id, user_id, domain_id, local_part, type, created_at) VALUES ('m-info', 'domains', 'd-manual', 'info', 'personal', 1)").run();
	sql.prepare("INSERT INTO mailboxes (id, user_id, domain_id, local_part, type, created_at) VALUES ('m-foreign', 'delegate', 'd-foreign', 'info', 'personal', 1)").run();
	let counter = 0;
	return {
		sql,
		env,
		/** A device key, and its admin token as the app gets it after password and code. */
		async admin(userId) {
			const { key } = await m.createDeviceKey(env, userId, `Phone ${(counter += 1)}`, ["jmap"]);
			const response = await m.adminSession.POST(
				new Request("https://mail.example/api/v1/me/admin-session", {
					method: "POST",
					headers: { "Content-Type": "application/json", Authorization: `Bearer ${key}` },
					body: JSON.stringify({ password: PASSWORD, code: await m.totp(TOTP_SECRET) }),
				}),
			);
			assert.equal(response.status, 200, `admin-session for ${userId}`);
			const { adminToken, scopes } = await response.json();
			return { key, adminToken, scopes };
		},
		async plainKey(userId) {
			return (await m.createDeviceKey(env, userId, `Phone ${(counter += 1)}`, ["jmap"])).key;
		},
		session: (userId) => m.createSession(env, userId),
	};
}

const call = (secret, path, method = "GET", body, headers = {}) =>
	new Request(`https://mail.example${path}`, {
		method,
		headers: { ...(secret ? { Authorization: `Bearer ${secret}` } : {}), "Content-Type": "application/json", ...headers },
		...(body === undefined ? {} : { body: typeof body === "string" ? body : JSON.stringify(body) }),
	});
const asAdmin = (a) => (path, method = "GET", body, headers = {}) => call(a.key, path, method, body, { "X-Tarle-Admin-Token": a.adminToken, ...headers });
const stripVolatile = (value) => JSON.parse(JSON.stringify(value));

test("parity: domain list, with DNS summaries, native equals web", async (t) => {
	const f = await createFixture(t);
	mockCloudflare(t);
	const a = await f.admin("domains");
	const req = asAdmin(a);
	const session = await f.session("domains");
	for (const query of ["", "?includeDns=true"]) {
		const native = await m.domainsV1.GET(req(`/api/v1/admin/domains${query}`));
		const web = await m.domainsWeb.GET(Object.assign(call(session, `/api/domains${query}`), { nextUrl: new URL(`https://mail.example/api/domains${query}`) }));
		assert.equal(native.status, 200);
		const nativeBody = await native.json();
		assert.deepEqual(nativeBody, await web.json());
		assert.deepEqual(nativeBody.domains.map((d) => d.id).sort(), ["d-manual", "d-real"], "only the caller's own domains");
		assert.equal("dns" in nativeBody, query !== "");
	}
});

test("parity: domain check and domain get answer the same on both", async (t) => {
	const f = await createFixture(t, { cloudflare: true });
	mockCloudflare(t, {
		"GET /zones?name=mail.example.test": [200, []],
		"GET /zones?name=example.test": [200, [{ id: "z9", name: "example.test" }]],
	});
	const a = await f.admin("domains");
	const req = asAdmin(a);
	const session = await f.session("domains");
	const native = await m.checkV1.POST(req("/api/v1/admin/domains/check", "POST", { hostname: "mail.example.test" }));
	const web = await m.checkWeb.POST(call(session, "/api/domains/check", "POST", { hostname: "mail.example.test" }));
	assert.equal(native.status, 200);
	assert.deepEqual(await native.json(), await web.json());

	const bad = await m.checkV1.POST(req("/api/v1/admin/domains/check", "POST", { hostname: "x" }));
	assert.equal(bad.status, 400);

	const got = await m.domainV1.GET(req("/api/v1/admin/domains/d-manual"), ctx("d-manual"));
	assert.deepEqual(await got.json(), await (await m.domainWeb.GET(call(session, "/api/domains/d-manual"), ctx("d-manual"))).json());
	assert.equal((await m.domainV1.GET(req("/api/v1/admin/domains/d-foreign"), ctx("d-foreign"))).status, 404, "another owner's domain");
});

test("patch dnsSkipped and delete", async (t) => {
	const f = await createFixture(t);
	mockCloudflare(t);
	const a = await f.admin("domains");
	const req = asAdmin(a);
	const patched = await m.domainV1.PATCH(req("/api/v1/admin/domains/d-manual", "PATCH", { dnsSkipped: true }), ctx("d-manual"));
	assert.equal(patched.status, 200);
	assert.equal(f.sql.prepare("SELECT dns_skipped AS v FROM domains WHERE id = 'd-manual'").get().v, 1);
	assert.equal((await m.domainV1.PATCH(req("/api/v1/admin/domains/d-manual", "PATCH", { dnsSkipped: "yes" }), ctx("d-manual"))).status, 400);
	assert.equal((await m.domainV1.PATCH(req("/api/v1/admin/domains/nope", "PATCH", { dnsSkipped: true }), ctx("nope"))).status, 404);
	const removed = await m.domainV1.DELETE(req("/api/v1/admin/domains/d-manual", "DELETE"), ctx("d-manual"));
	assert.equal(removed.status, 200);
	assert.equal(f.sql.prepare("SELECT COUNT(*) AS n FROM domains WHERE id = 'd-manual'").get().n, 0);
});

test("parity: domain routing rule create, list, update, delete, with a catch-all", async (t) => {
	const f = await createFixture(t);
	const a = await f.admin("domains");
	const req = asAdmin(a);
	const session = await f.session("domains");
	const rule = { domainId: "d-manual", matchValue: "*", action: "store", mailboxId: "m-info", priority: 5 };

	const nativeCreate = await m.rulesV1.POST(req("/api/v1/admin/routing-rules", "POST", rule));
	const webCreate = await m.rulesWeb.POST(call(session, "/api/routing-rules/domain", "POST", rule));
	assert.equal(nativeCreate.status, 200);
	assert.equal(webCreate.status, 200);
	const [nativeId, webId] = [(await nativeCreate.json()).id, (await webCreate.json()).id];
	assert.notEqual(nativeId, webId);
	const columns = (id) => {
		const row = { ...f.sql.prepare("SELECT * FROM routing_rules WHERE id = ?").get(id) };
		for (const volatile of ["id", "created_at", "updated_at"]) delete row[volatile];
		return row;
	};
	assert.deepEqual(columns(nativeId), columns(webId));
	assert.equal(columns(nativeId).scope, "domain");
	assert.equal(columns(nativeId).match_value, "*");
	assert.equal(columns(nativeId).user_id, "domains");

	const listed = await m.rulesV1.GET(req("/api/v1/admin/routing-rules?domainId=d-manual"));
	const body = await listed.json();
	assert.equal(listed.status, 200);
	assert.equal(body.rules.length, 2);
	assert.deepEqual(body.mailboxes.map((x) => x.id), ["m-info"]);
	const web = await m.rulesWeb.GET(call(session, "/api/routing-rules/domain?domainId=d-manual"));
	assert.deepEqual(stripVolatile(body), stripVolatile(await web.json()));
	const domainsList = await m.rulesV1.GET(req("/api/v1/admin/routing-rules?list=true"));
	assert.deepEqual((await domainsList.json()).domains.map((d) => d.id).sort(), ["d-manual", "d-real"]);

	const updated = await m.ruleV1.PATCH(req(`/api/v1/admin/routing-rules/${nativeId}`, "PATCH", { ...rule, action: "reject", rejectReason: "Blocked", mailboxId: undefined, domainId: "d-real" }), ctx(nativeId));
	assert.equal(updated.status, 200);
	assert.equal(columns(nativeId).action, "reject");
	assert.equal(f.sql.prepare("SELECT domain_id AS v FROM routing_rules WHERE id = ?").get(nativeId).v, "d-manual", "a rule cannot move to another domain");

	assert.equal((await m.ruleV1.DELETE(req(`/api/v1/admin/routing-rules/${nativeId}`, "DELETE"), ctx(nativeId))).status, 200);
	assert.equal(f.sql.prepare("SELECT COUNT(*) AS n FROM routing_rules WHERE id = ?").get(nativeId).n, 0);
	assert.equal((await m.ruleV1.DELETE(req(`/api/v1/admin/routing-rules/${nativeId}`, "DELETE"), ctx(nativeId))).status, 404);
	assert.equal((await m.rulesV1.POST(req("/api/v1/admin/routing-rules", "POST", { ...rule, matchValue: "" }))).status, 400);
	assert.equal((await m.rulesV1.POST(req("/api/v1/admin/routing-rules", "POST", "{not json"))).status, 400);
});

test("domain rules: another owner's domain or mailbox is refused", async (t) => {
	const f = await createFixture(t);
	const a = await f.admin("domains");
	const req = asAdmin(a);
	const base = { matchValue: "*", action: "store" };
	assert.equal((await m.rulesV1.POST(req("/api/v1/admin/routing-rules", "POST", { ...base, domainId: "d-foreign", mailboxId: "m-foreign" }))).status, 403);
	assert.equal((await m.rulesV1.POST(req("/api/v1/admin/routing-rules", "POST", { ...base, domainId: "d-manual", mailboxId: "m-foreign" }))).status, 403);
	assert.equal((await m.rulesV1.GET(req("/api/v1/admin/routing-rules?domainId=d-foreign"))).status, 403);
	assert.equal((await m.rulesV1.GET(req("/api/v1/admin/routing-rules"))).status, 400);
});

test("401 without a key, 403 without the admin token or with a bad one", async (t) => {
	const f = await createFixture(t);
	const a = await f.admin("domains");
	const url = "/api/v1/admin/domains";
	assert.equal((await m.domainsV1.GET(call(null, url))).status, 401);
	assert.equal((await m.domainsV1.GET(call("ep_unknown", url))).status, 401);

	const noToken = await m.domainsV1.GET(call(a.key, url));
	assert.equal(noToken.status, 403);
	assert.deepEqual(await noToken.json(), { error: "Admin token required" });
	const badToken = await m.domainsV1.GET(call(a.key, url, "GET", undefined, { "X-Tarle-Admin-Token": "nope" }));
	assert.equal(badToken.status, 403);
	assert.deepEqual(await badToken.json(), { error: "Invalid admin token" });
	// The token is bound to its key: another key of the same admin cannot use it.
	const other = await f.plainKey("domains");
	assert.equal((await m.domainsV1.GET(call(other, url, "GET", undefined, { "X-Tarle-Admin-Token": a.adminToken }))).status, 403);
	// Every method of every group is closed without the token.
	for (const [route, method, path] of [
		[m.domainsV1.POST, "POST", url],
		[m.rulesV1.POST, "POST", "/api/v1/admin/routing-rules"],
		[m.checkV1.POST, "POST", `${url}/check`],
	]) assert.equal((await route(call(a.key, path, method, {}))).status, 403, path);
	for (const [route, method, path] of [
		[m.domainV1.DELETE, "DELETE", `${url}/d-manual`],
		[m.sendingV1.PUT, "PUT", `${url}/d-manual/sending`],
		[m.bimiV1.PUT, "PUT", `${url}/d-manual/bimi`],
		[m.ruleV1.DELETE, "DELETE", "/api/v1/admin/routing-rules/r"],
	]) assert.equal((await route(call(a.key, path, method, {}), ctx("d-manual"))).status, 403, path);
	assert.equal(f.sql.prepare("SELECT COUNT(*) AS n FROM domains").get().n, 3, "nothing was deleted");
});

test("an admin without domain rights has no admin:domains token: 403, and a demotion closes it at once", async (t) => {
	const f = await createFixture(t);
	const delegate = await f.admin("delegate");
	assert.deepEqual(delegate.scopes, ["admin:users"]);
	assert.equal((await m.domainsV1.GET(asAdmin(delegate)("/api/v1/admin/domains"))).status, 403);
	assert.equal((await m.rulesV1.GET(asAdmin(delegate)("/api/v1/admin/routing-rules?list=true"))).status, 403);

	const a = await f.admin("domains");
	assert.equal((await m.domainsV1.GET(asAdmin(a)("/api/v1/admin/domains"))).status, 200);
	f.sql.prepare("UPDATE users SET can_manage_domains = 0 WHERE id = 'domains'").run();
	assert.equal((await m.domainsV1.GET(asAdmin(a)("/api/v1/admin/domains"))).status, 403);

	// A plain device key and a non-admin account never get past it either.
	const member = await f.plainKey("member");
	assert.equal((await m.domainsV1.GET(call(member, "/api/v1/admin/domains", "GET", undefined, { "X-Tarle-Admin-Token": a.adminToken }))).status, 403);
});

test("sending PUT refuses provider credentials on native with 400 and changes nothing", async (t) => {
	const f = await createFixture(t);
	mockCloudflare(t);
	const a = await f.admin("domains");
	const req = asAdmin(a);
	for (const extra of [{ apiKey: "re_secret" }, { resendApiKey: "x" }, { smtp: { host: "h", password: "p" } }, { accessKeyId: "A", secretAccessKey: "S" }, { credentials: { token: "t" } }]) {
		const response = await m.sendingV1.PUT(req("/api/v1/admin/domains/d-manual/sending", "PUT", { provider: "resend", ...extra }), ctx("d-manual"));
		assert.equal(response.status, 400, JSON.stringify(extra));
		const body = await response.json();
		assert.equal(body.code, "credentials_web_only");
		assert.match(body.error, /web administration/);
	}
	assert.equal(f.sql.prepare("SELECT sending_provider AS v FROM domains WHERE id = 'd-manual'").get().v, "none");
	const receiving = await m.receivingV1.PUT(req("/api/v1/admin/domains/d-manual/receiving", "PUT", { provider: "ses", secretAccessKey: "S" }), ctx("d-manual"));
	assert.equal(receiving.status, 400);
	const setup = await m.receivingSetupV1.POST(req("/api/v1/admin/domains/d-manual/receiving/resend", "POST", { apiKey: "k" }), ctx("d-manual", "resend"));
	assert.equal(setup.status, 400);
	assert.equal(f.sql.prepare("SELECT receiving_provider AS v FROM domains WHERE id = 'd-manual'").get().v, "cloudflare");

	// The same choice without credentials is stored.
	const ok = await m.sendingV1.PUT(req("/api/v1/admin/domains/d-manual/sending", "PUT", { provider: "resend" }), ctx("d-manual"));
	assert.equal(ok.status, 200);
	assert.equal((await ok.json()).domain.sendingProvider, "resend");
	assert.equal((await m.sendingV1.PUT(req("/api/v1/admin/domains/d-manual/sending", "PUT", { provider: "nope" }), ctx("d-manual"))).status, 400);
	const recvOk = await m.receivingV1.PUT(req("/api/v1/admin/domains/d-manual/receiving", "PUT", { provider: "none" }), ctx("d-manual"));
	assert.equal((await recvOk.json()).domain.receivingProvider, "none");
});

test("MX_CONFLICT is a 409 with the conflicting records on sending and receiving, and replaceMx goes through", async (t) => {
	const f = await createFixture(t, { cloudflare: true });
	const foreignMx = { id: "mx1", type: "MX", name: "real.test", content: "mx.other-mail.test", priority: 10 };
	let dkimCreated = false;
	const calls = mockCloudflare(t, {
		"GET /zones/z1/email/sending/subdomains": () => [200, dkimCreated ? [{ tag: "tag1", name: "real.test", enabled: true }] : []],
		"POST /zones/z1/email/sending/subdomains": () => {
			if (dkimCreated) return [200, { tag: "tag1", name: "real.test", enabled: true }];
			return [dkimCreated ? 200 : 401, null, [{ code: 2036, message: "Unauthorized" }]];
		},
		"GET /zones/z1/dns_records?type=MX": () => [200, dkimCreated ? [] : [foreignMx]],
		"DELETE /zones/z1/dns_records/mx1": () => {
			dkimCreated = true;
			return [200, { id: "mx1" }];
		},
		"GET /zones/z1": [200, { id: "z1", name: "real.test" }],
	});
	const a = await f.admin("domains");
	const req = asAdmin(a);

	const sending = await m.sendingV1.PUT(req("/api/v1/admin/domains/d-real/sending", "PUT", { provider: "cloudflare" }), ctx("d-real"));
	assert.equal(sending.status, 409);
	assert.deepEqual(await sending.json(), {
		error: "Cloudflare Email Sending cannot be enabled while this domain has MX records for another mail service. Replace them to send with Cloudflare.",
		code: "MX_CONFLICT",
		records: [{ content: "mx.other-mail.test", priority: 10 }],
	});
	assert.equal(f.sql.prepare("SELECT sending_provider AS v FROM domains WHERE id = 'd-real'").get().v, "cloudflare", "the choice is kept");
	assert.ok(!calls.some((c) => c.startsWith("DELETE")), "nothing deleted without replaceMx");

	const receiving = await m.receivingSetupV1.POST(req("/api/v1/admin/domains/d-real/receiving/cloudflare", "POST", {}), ctx("d-real", "cloudflare"));
	assert.equal(receiving.status, 409);
	const receivingBody = await receiving.json();
	assert.equal(receivingBody.code, "MX_CONFLICT");
	assert.deepEqual(receivingBody.records, [{ content: "mx.other-mail.test", priority: 10 }]);
	assert.ok(!calls.some((c) => c.startsWith("DELETE")));

	const replaced = await m.sendingV1.PUT(req("/api/v1/admin/domains/d-real/sending", "PUT", { provider: "cloudflare", replaceMx: true }), ctx("d-real"));
	assert.equal(replaced.status, 200);
	assert.ok(calls.includes("DELETE /zones/z1/dns_records/mx1"));
});

test("connect a domain: a Cloudflare MX conflict is 409 MX_RECORDS_CONFLICT", async (t) => {
	const f = await createFixture(t, { cloudflare: true });
	mockCloudflare(t, {
		"GET /zones?name=new.test": [200, [{ id: "z7", name: "new.test" }]],
		"GET /zones/z7": [200, { id: "z7", name: "new.test" }],
		"POST /zones/z7/email/routing": [400, null, [{ code: 2008, message: "MX records exist" }]],
		"GET /zones/z7/email/routing": [200, { enabled: false }],
		"GET /zones/z7/email/sending": [200, []],
		"GET /zones/z7/dns_records": [200, []],
	});
	const a = await f.admin("domains");
	const req = asAdmin(a);
	const response = await m.domainsV1.POST(req("/api/v1/admin/domains", "POST", { hostname: "new.test", enableRouting: true }));
	const body = await response.json();
	assert.equal(response.status, 409, JSON.stringify(body));
	assert.equal(body.code, "MX_RECORDS_CONFLICT");
	assert.equal((await m.domainsV1.POST(req("/api/v1/admin/domains", "POST", { hostname: "x" }))).status, 400);
	assert.equal((await m.domainsV1.POST(req("/api/v1/admin/domains", "POST", "{broken"))).status, 400);
});

test("manual-DNS domain: connect with skipDns, dns view, health, fallback and tracking", async (t) => {
	const f = await createFixture(t);
	mockCloudflare(t);
	const a = await f.admin("domains");
	const req = asAdmin(a);
	const connected = await m.domainsV1.POST(req("/api/v1/admin/domains", "POST", { hostname: "Skip.Example.test", skipDns: true, enableRouting: false }));
	assert.equal(connected.status, 200, await connected.clone().text());
	const added = (await connected.json()).domain;
	assert.equal(added.hostname, "skip.example.test");
	assert.equal(added.userId, "domains");

	assert.equal((await m.dnsV1.GET(req(`/api/v1/admin/domains/${added.id}/dns`), ctx(added.id))).status, 200);

	const fallback = await m.fallbackV1.PUT(req("/api/v1/admin/domains/d-manual/fallback", "PUT", { fallback: ["resend", "ses", "resend"] }), ctx("d-manual"));
	assert.equal(fallback.status, 200);
	assert.deepEqual((await (await m.fallbackV1.GET(req("/api/v1/admin/domains/d-manual/fallback"), ctx("d-manual"))).json()).fallback, (await fallback.json()).fallback);
	assert.equal((await m.fallbackV1.PUT(req("/api/v1/admin/domains/d-manual/fallback", "PUT", { fallback: ["carrier-pigeon"] }), ctx("d-manual"))).status, 400);

	const tracking = await m.trackingV1.PUT(req("/api/v1/admin/domains/d-manual/tracking", "PUT", { hostname: "t.manual.test" }), ctx("d-manual"));
	assert.equal(tracking.status, 200);
	assert.deepEqual(await tracking.json(), { hostname: "t.manual.test", available: true });
	assert.deepEqual(await (await m.trackingV1.GET(req("/api/v1/admin/domains/d-manual/tracking"), ctx("d-manual"))).json(), { hostname: "t.manual.test", available: true });
	assert.equal((await m.trackingV1.PUT(req("/api/v1/admin/domains/d-manual/tracking", "PUT", { hostname: "evil.example" }), ctx("d-manual"))).status, 400);

	assert.equal((await m.healthV1.POST(req("/api/v1/admin/domains/d-manual/health", "POST", { keys: [] }), ctx("d-manual"))).status, 400);
	assert.equal((await m.healthV1.GET(req("/api/v1/admin/domains/d-foreign/health"), ctx("d-foreign"))).status, 404);
});

test("BIMI logo: at most 32 KB, stored and removed", async (t) => {
	const f = await createFixture(t);
	mockCloudflare(t);
	const a = await f.admin("domains");
	const req = asAdmin(a);
	const url = "/api/v1/admin/domains/d-manual/bimi";

	const svg = (padding = 0) =>
		`<?xml version="1.0" encoding="UTF-8"?><svg xmlns="http://www.w3.org/2000/svg" version="1.2" baseProfile="tiny-ps" viewBox="0 0 100 100"><title>Logo</title><rect width="100" height="100" fill="#123456"/>${"<!-- -->".repeat(padding)}</svg>`;
	const tooBig = svg(5000);
	assert.ok(new TextEncoder().encode(tooBig).length > 32 * 1024);

	const refused = await m.bimiV1.PUT(req(url, "PUT", { svg: tooBig }), ctx("d-manual"));
	assert.equal(refused.status, 400);
	assert.match((await refused.json()).error, /larger than 32 KB/);

	const huge = await m.bimiV1.PUT(req(url, "PUT", { svg: "x".repeat(70 * 1024) }, { "Content-Length": String(70 * 1024) }), ctx("d-manual"));
	assert.equal(huge.status, 413);

	assert.equal((await m.bimiV1.PUT(req(url, "PUT", { svg: "  " }), ctx("d-manual"))).status, 400);
	assert.equal((await m.bimiV1.PUT(req(url, "PUT", { svg: "<html></html>" }), ctx("d-manual"))).status, 400);

	const stored = await m.bimiV1.PUT(req(url, "PUT", { svg: svg() }), ctx("d-manual"));
	const body = await stored.json();
	assert.equal(stored.status, 200, JSON.stringify(body));
	assert.equal(stored.headers.get("Cache-Control"), "no-store");
	assert.deepEqual(await (await m.bimiV1.GET(req(url), ctx("d-manual"))).json(), body);
	const removed = await m.bimiV1.DELETE(req(url, "DELETE"), ctx("d-manual"));
	assert.equal(removed.status, 200, await removed.clone().text());
});
