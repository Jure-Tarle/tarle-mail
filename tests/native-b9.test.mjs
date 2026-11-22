import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readdirSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-native-b9-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The B9 routes and the web routes they share handlers with run for real against an in-memory SQLite
// database, with the real admin-session sign-in (password and TOTP). Only the environment lookup is stubbed.
await build({
	stdin: {
		contents: `
			export * as adminSession from "./src/app/api/v1/me/admin-session/route.ts";
			export * as generalV1 from "./src/app/api/v1/admin/system/general/route.ts";
			export * as providersV1 from "./src/app/api/v1/admin/system/providers/route.ts";
			export * as providerV1 from "./src/app/api/v1/admin/system/providers/[provider]/route.ts";
			export * as usageV1 from "./src/app/api/v1/admin/system/usage/route.ts";
			export * as aiUsageV1 from "./src/app/api/v1/admin/system/ai-usage/route.ts";
			export * as auditV1 from "./src/app/api/v1/admin/system/audit-logs/route.ts";
			export * as activityV1 from "./src/app/api/v1/admin/system/activity/route.ts";
			export * as webhooksV1 from "./src/app/api/v1/admin/system/webhooks/route.ts";
			export * as webhookV1 from "./src/app/api/v1/admin/system/webhooks/[id]/route.ts";
			export * as webhookTestV1 from "./src/app/api/v1/admin/system/webhooks/[id]/test/route.ts";
			export * as deliveriesV1 from "./src/app/api/v1/admin/system/webhooks/[id]/deliveries/route.ts";
			export * as retryV1 from "./src/app/api/v1/admin/system/webhooks/[id]/deliveries/[deliveryId]/retry/route.ts";
			export * as backupsV1 from "./src/app/api/v1/admin/system/backups/route.ts";
			export * as backupV1 from "./src/app/api/v1/admin/system/backups/[id]/route.ts";
			export * as brandingV1 from "./src/app/api/v1/admin/system/branding/route.ts";
			export * as generalWeb from "./src/app/api/admin/general/route.ts";
			export * as providersWeb from "./src/app/api/admin/providers/route.ts";
			export * as webhooksWeb from "./src/app/api/webhooks/route.ts";
			export * as webhookWeb from "./src/app/api/webhooks/[id]/route.ts";
			export * as auditWeb from "./src/app/api/audit-logs/route.ts";
			export * as activityWeb from "./src/app/api/activity/route.ts";
			export * as backupsWeb from "./src/app/api/backups/route.ts";
			export { createDeviceKey } from "./src/lib/auth/device-keys.ts";
			export { createSession } from "./src/lib/auth/session.ts";
			export { hashPassword } from "./src/lib/auth/password.ts";
			export { generateTotpSecret, totp } from "./src/lib/auth/totp.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "native-b9-entry.ts",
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
					"@/lib/cloudflare": "export function getEnv() { return globalThis.nativeB9Env; }",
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
const idParams = (id) => ({ params: Promise.resolve({ id }) });

/** A tiny R2 stand-in: enough for the usage settings and the backup runner. */
function fakeBucket() {
	const objects = new Map();
	return {
		objects,
		async put(key, value) {
			const text = typeof value === "string" ? value : JSON.stringify(value);
			objects.set(key, text);
			return { size: text.length };
		},
		async get(key) {
			return objects.has(key) ? { text: async () => objects.get(key) } : null;
		},
		async delete(key) {
			objects.delete(key);
		},
	};
}

async function createFixture(t) {
	m.clearApiKeyVerificationCache();
	const database = new m.SqliteDatabase(":memory:");
	const env = { DB: database, BUCKET: fakeBucket(), LOGIN_RATE_LIMIT: { limit: async () => ({ success: true }) } };
	globalThis.nativeB9Env = env;
	t.after(() => {
		database.db.close();
		m.clearApiKeyVerificationCache();
		delete globalThis.nativeB9Env;
	});
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	const sql = database.db;
	const insertUser = sql.prepare(
		"INSERT INTO users (id, email, name, password_hash, role, is_primary_admin, can_manage_users, can_manage_domains, totp_secret, totp_enabled, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 1)",
	);
	// id, role, primary, canManageUsers, canManageDomains
	for (const [id, role, primary, manageUsers, manageDomains] of [["admin", "admin", 1, 0, 0], ["delegate", "admin", 0, 1, 1], ["member", "user", 0, 0, 0]]) {
		insertUser.run(id, `${id}@one.test`, id, PASSWORD_HASH, role, primary, manageUsers, manageDomains, TOTP_SECRET);
	}
	let counter = 0;
	return {
		sql,
		env,
		async key(userId) {
			const { id, key } = await m.createDeviceKey(env, userId, `Phone ${(counter += 1)}`, ["jmap"]);
			return { id, key };
		},
		/** Device key plus a live admin token, as the app has after the second-factor sign-in. */
		async admin(userId) {
			const { key } = await this.key(userId);
			const response = await m.adminSession.POST(new Request("https://mail.example/api/v1/me/admin-session", {
				method: "POST",
				headers: { "Content-Type": "application/json", Authorization: `Bearer ${key}` },
				body: JSON.stringify({ password: PASSWORD, code: await m.totp(TOTP_SECRET) }),
			}));
			assert.equal(response.status, 200, `admin-session for ${userId}`);
			const { adminToken, scopes } = await response.json();
			return { key, adminToken, scopes };
		},
		session: (userId) => m.createSession(env, userId),
	};
}

/** A native admin request (device key and admin token) or, with `token` null, a plain key request. */
const v1 = (admin, path, method = "GET", body, token = admin.adminToken) =>
	new Request(`https://mail.example${path}`, {
		method,
		headers: {
			"Content-Type": "application/json",
			Authorization: `Bearer ${admin.key}`,
			...(token ? { "X-Tarle-Admin-Token": token } : {}),
		},
		...(body === undefined ? {} : { body: JSON.stringify(body) }),
	});
const web = (session, path, method = "GET", body) =>
	new Request(`https://mail.example${path}`, {
		method,
		headers: { "Content-Type": "application/json", ...(session ? { Authorization: `Bearer ${session}` } : {}) },
		...(body === undefined ? {} : { body: JSON.stringify(body) }),
	});
const json = (response) => response.json();

const ROUTES = [
	["general", () => m.generalV1.GET, "/general"],
	["providers", () => m.providersV1.GET, "/providers"],
	["usage", () => m.usageV1.GET, "/usage"],
	["ai-usage", () => m.aiUsageV1.GET, "/ai-usage"],
	["audit-logs", () => m.auditV1.GET, "/audit-logs"],
	["activity", () => m.activityV1.GET, "/activity"],
	["webhooks", () => m.webhooksV1.GET, "/webhooks"],
	["backups", () => m.backupsV1.GET, "/backups"],
	["branding", () => m.brandingV1.GET, "/branding"],
];

test("no key is 401; a device key without the admin token is 403; a garbage token is 403", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	for (const [name, handler, path] of ROUTES) {
		const url = `/api/v1/admin/system${path}`;
		const anonymous = await handler()(new Request(`https://mail.example${url}`));
		assert.equal(anonymous.status, 401, `${name} without key`);
		const noToken = await handler()(v1(admin, url, "GET", undefined, null));
		assert.equal(noToken.status, 403, `${name} without token`);
		assert.deepEqual(await json(noToken), { error: "Admin token required" });
		const garbage = await handler()(v1(admin, url, "GET", undefined, "not-a-token"));
		assert.equal(garbage.status, 403, `${name} with a bad token`);
		const ok = await handler()(v1(admin, url));
		assert.notEqual(ok.status, 401, `${name} with token`);
		assert.notEqual(ok.status, 403, `${name} with token`);
	}
});

test("a delegated admin gets no admin:system scope, so every route is 403 for it", async (t) => {
	const f = await createFixture(t);
	const delegate = await f.admin("delegate");
	assert.deepEqual(delegate.scopes.sort(), ["admin:domains", "admin:users"]);
	for (const [name, handler, path] of ROUTES) {
		const response = await handler()(v1(delegate, `/api/v1/admin/system${path}`));
		assert.equal(response.status, 403, name);
	}
	const limit = () => f.sql.prepare("SELECT outbound_attachment_max_mb AS mb FROM app_settings WHERE id = 'default'").get()?.mb;
	const before = limit();
	const write = await m.generalV1.PUT(v1(delegate, "/api/v1/admin/system/general", "PUT", { outboundAttachmentMaxMb: before === 5 ? 6 : 5 }));
	assert.equal(write.status, 403);
	assert.equal(limit(), before);
	// A plain user cannot even sign in for an admin token.
	const { key } = await f.key("member");
	const response = await m.adminSession.POST(new Request("https://mail.example/api/v1/me/admin-session", { method: "POST", headers: { "Content-Type": "application/json", Authorization: `Bearer ${key}` }, body: JSON.stringify({ password: PASSWORD, code: await m.totp(TOTP_SECRET) }) }));
	assert.equal(response.status, 403);
});

test("general settings: v1 and web read and write the same values and refuse the same input", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const session = await f.session("admin");

	const first = { outboundAttachmentMaxMb: 12, driveStorageLimitGb: 5, defaultMailboxStorageLimitGb: 2, defaultMailboxDailySendLimit: 300 };
	const written = await m.generalV1.PUT(v1(admin, "/api/v1/admin/system/general", "PUT", first));
	assert.equal(written.status, 200);
	assert.equal(written.headers.get("cache-control"), "no-store");
	const native = await json(written);
	assert.deepEqual(native, first);
	assert.deepEqual(await json(await m.generalWeb.GET(web(session, "/api/admin/general"))), native);

	const second = { outboundAttachmentMaxMb: 7, driveStorageLimitGb: null, defaultMailboxStorageLimitGb: null, defaultMailboxDailySendLimit: null };
	const viaWeb = await json(await m.generalWeb.PUT(web(session, "/api/admin/general", "PUT", second)));
	assert.deepEqual(await json(await m.generalV1.GET(v1(admin, "/api/v1/admin/system/general"))), viaWeb);
	assert.deepEqual(viaWeb, second);

	for (const bad of [{}, { outboundAttachmentMaxMb: 0 }, { outboundAttachmentMaxMb: 1000 }, { defaultMailboxDailySendLimit: -1 }, null]) {
		const nativeBad = await m.generalV1.PUT(v1(admin, "/api/v1/admin/system/general", "PUT", bad));
		const webBad = await m.generalWeb.PUT(web(session, "/api/admin/general", "PUT", bad));
		assert.equal(nativeBad.status, 400, JSON.stringify(bad));
		assert.equal(webBad.status, 400);
		assert.deepEqual(await json(nativeBad), await json(webBad));
	}
	// Nothing was changed by the refused writes.
	assert.deepEqual(await json(await m.generalV1.GET(v1(admin, "/api/v1/admin/system/general"))), second);
});

test("providers: status without credentials, caps changeable, credential fields are 400", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const session = await f.session("admin");
	const url = "/api/v1/admin/system/providers";

	const list = await m.providersV1.GET(v1(admin, url));
	assert.equal(list.status, 200);
	const body = await json(list);
	assert.deepEqual(body, await json(await m.providersWeb.GET(web(session, "/api/admin/providers"))));
	assert.ok(body.providers.some((provider) => provider.provider === "brevo"));
	assert.doesNotMatch(JSON.stringify(body), /apiKey|secret|password|credentials/i);

	const put = (provider, payload) => m.providerV1.PUT(v1(admin, `${url}/${provider}`, "PUT", payload), { params: Promise.resolve({ provider }) });
	const set = await put("brevo", { limit: { daily: 100, monthly: 2000 } });
	assert.equal(set.status, 200);
	assert.deepEqual((await json(set)).status.limit, { daily: 100, monthly: 2000 });
	const read = await json(await m.providersV1.GET(v1(admin, url)));
	assert.deepEqual(read.providers.find((provider) => provider.provider === "brevo").limit, { daily: 100, monthly: 2000 });
	assert.deepEqual((await json(await put("brevo", { limit: { daily: null, monthly: null } }))).status.limit, { daily: null, monthly: null });

	const before = f.sql.prepare("SELECT brevo_api_key, mailjet_config, smtp_config, provider_limits FROM app_settings").get();
	for (const bad of [
		{ credentials: { apiKey: "xkeysib-secret" } },
		{ credentials: { apiKey: "xkeysib-secret" }, limit: { daily: 1, monthly: null } },
		{ limit: { daily: 1, monthly: null }, apiKey: "xkeysib-secret" },
		{ limit: { daily: 0, monthly: null } },
		{},
	]) {
		const response = await put("brevo", bad);
		assert.equal(response.status, 400, JSON.stringify(bad));
		assert.doesNotMatch(JSON.stringify(await json(response)), /xkeysib/);
	}
	assert.deepEqual(f.sql.prepare("SELECT brevo_api_key, mailjet_config, smtp_config, provider_limits FROM app_settings").get(), before);
	assert.equal((await put("nope", { limit: { daily: 1, monthly: 1 } })).status, 404);
	assert.equal(m.providerV1.POST, undefined);
	assert.equal(m.providerV1.DELETE, undefined);
});

test("usage: billing day set through v1 is validated like the web route", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const url = "/api/v1/admin/system/usage";
	const ok = await m.usageV1.PUT(v1(admin, url, "PUT", { billingDay: 15 }));
	assert.equal(ok.status, 200);
	assert.deepEqual(await json(ok), { billingDay: 15 });
	assert.deepEqual(JSON.parse(f.env.BUCKET.objects.get("config/usage.json")), { billingDay: 15 });
	for (const bad of [{ billingDay: 0 }, { billingDay: 29 }, { billingDay: "5" }, { billingDay: 1.5 }, {}]) {
		assert.equal((await m.usageV1.PUT(v1(admin, url, "PUT", bad))).status, 400, JSON.stringify(bad));
	}
	assert.deepEqual(JSON.parse(f.env.BUCKET.objects.get("config/usage.json")), { billingDay: 15 });
});

test("ai-usage: totals, page validation and paging", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const insert = f.sql.prepare("INSERT INTO ai_usage (id, provider, model, source, input_tokens, output_tokens, created_at) VALUES (?, 'p', 'm', 'agent', 10, 5, ?)");
	for (let i = 0; i < 25; i += 1) insert.run(`u${String(i).padStart(2, "0")}`, 1_700_000_000 + i);
	const page1 = await json(await m.aiUsageV1.GET(v1(admin, "/api/v1/admin/system/ai-usage")));
	assert.equal(page1.totals.requests, 25);
	assert.equal(page1.totals.totalTokens, 375);
	assert.equal(page1.rows.length, 20);
	assert.equal(page1.totalPages, 2);
	const page2 = await json(await m.aiUsageV1.GET(v1(admin, "/api/v1/admin/system/ai-usage?page=2")));
	assert.equal(page2.rows.length, 5);
	assert.equal((await m.aiUsageV1.GET(v1(admin, "/api/v1/admin/system/ai-usage?page=0"))).status, 400);
});

test("audit logs and activity: same rows as the web routes, paged, limit capped at 200", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const session = await f.session("admin");
	const insert = f.sql.prepare("INSERT INTO audit_logs (id, actor_user_id, action, metadata, created_at) VALUES (?, ?, ?, ?, ?)");
	for (let i = 0; i < 250; i += 1) insert.run(`a${String(i).padStart(3, "0")}`, "admin", i % 2 ? "auth.logout" : "auth.login", null, 1_700_000_000 + i);
	insert.run("other", "admin", "domain.created", null, 1_800_000_000);
	const get = (path) => m.auditV1.GET(v1(admin, `/api/v1/admin/system/audit-logs${path}`));

	const defaults = await json(await get(""));
	assert.equal(defaults.auditLogs.length, 100);
	assert.equal(defaults.auditLogs[0].id, "a249");
	assert.ok(defaults.auditLogs.every((row) => row.action === "auth.login" || row.action === "auth.logout"));
	assert.deepEqual(defaults, await json(await m.auditWeb.GET(web(session, "/api/audit-logs"))));

	assert.equal((await json(await get("?limit=1000"))).auditLogs.length, 200);
	assert.equal((await json(await get("?limit=abc"))).auditLogs.length, 100);
	const pageA = (await json(await get("?limit=3&offset=0"))).auditLogs.map((row) => row.id);
	const pageB = (await json(await get("?limit=3&offset=3"))).auditLogs.map((row) => row.id);
	assert.deepEqual(pageA, ["a249", "a248", "a247"]);
	assert.deepEqual(pageB, ["a246", "a245", "a244"]);
	assert.equal((await json(await get("?limit=50&offset=240"))).auditLogs.length, 10);
	assert.deepEqual((await json(await get("?limit=3&offset=-5"))).auditLogs.map((row) => row.id), pageA);

	const activity = await json(await m.activityV1.GET(v1(admin, "/api/v1/admin/system/activity?limit=2&offset=1")));
	assert.deepEqual(activity.activities.map((row) => row.id), ["a248", "a247"]);
	assert.deepEqual(await json(await m.activityV1.GET(v1(admin, "/api/v1/admin/system/activity"))), await json(await m.activityWeb.GET(web(session, "/api/activity"))));
});

test("webhooks: create, list, rotate the secret, update, delete; the secret appears only on create and rotate", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const session = await f.session("admin");
	const base = "/api/v1/admin/system/webhooks";
	const input = { url: "https://hooks.example.com/tarle", events: ["message.inbound"], description: "  Ops  ", maxAttempts: 3 };

	const created = await m.webhooksV1.POST(v1(admin, base, "POST", input));
	assert.equal(created.status, 200);
	assert.equal(created.headers.get("cache-control"), "no-store");
	const hook = await json(created);
	assert.match(hook.secret, /^whsec_/);
	assert.equal(f.sql.prepare("SELECT secret FROM webhooks WHERE id = ?").get(hook.id).secret, hook.secret);

	// The web route creates the same shape and stores the same normalised values.
	const viaWeb = await json(await m.webhooksWeb.POST(web(session, "/api/webhooks", "POST", input)));
	assert.deepEqual(Object.keys(viaWeb).sort(), Object.keys(hook).sort());
	const row = (id) => f.sql.prepare("SELECT url, description, events, enabled, max_attempts, user_id FROM webhooks WHERE id = ?").get(id);
	assert.deepEqual(row(hook.id), row(viaWeb.id));
	assert.equal(row(hook.id).description, "Ops");

	const list = await json(await m.webhooksV1.GET(v1(admin, base)));
	assert.deepEqual(list.webhooks.map((entry) => entry.id).sort(), [hook.id, viaWeb.id].sort());
	assert.deepEqual(list, await json(await m.webhooksWeb.GET(web(session, "/api/webhooks"))));
	assert.ok(!JSON.stringify(list).includes(hook.secret));
	const single = await json(await m.webhookV1.GET(v1(admin, `${base}/${hook.id}`), idParams(hook.id)));
	assert.equal(single.webhook.url, input.url);
	assert.ok(!JSON.stringify(single).includes(hook.secret));

	const rotated = await m.webhookV1.PATCH(v1(admin, `${base}/${hook.id}`, "PATCH", { rotateSecret: true }), idParams(hook.id));
	assert.equal(rotated.status, 200);
	assert.equal(rotated.headers.get("cache-control"), "no-store");
	const { secret } = await json(rotated);
	assert.match(secret, /^whsec_/);
	assert.notEqual(secret, hook.secret);
	assert.equal(f.sql.prepare("SELECT secret FROM webhooks WHERE id = ?").get(hook.id).secret, secret);
	// The web route rotates the same way.
	const webRotated = await json(await m.webhookWeb.PATCH(web(session, `/api/webhooks/${viaWeb.id}`, "PATCH", { rotateSecret: true }), idParams(viaWeb.id)));
	assert.deepEqual(Object.keys(webRotated).sort(), ["ok", "secret"]);

	const updated = await m.webhookV1.PATCH(v1(admin, `${base}/${hook.id}`, "PATCH", { enabled: false, maxAttempts: 5 }), idParams(hook.id));
	assert.deepEqual(await json(updated), { ok: true });
	assert.equal(row(hook.id).enabled, 0);
	assert.equal(row(hook.id).max_attempts, 5);
	assert.equal((await m.webhookV1.PATCH(v1(admin, `${base}/${hook.id}`, "PATCH", {}), idParams(hook.id))).status, 400);
	assert.equal((await m.webhookV1.PATCH(v1(admin, `${base}/${hook.id}`, "PATCH", { url: "http://insecure.example.com" }), idParams(hook.id))).status, 400);
	assert.equal((await m.webhooksV1.POST(v1(admin, base, "POST", { url: "http://insecure.example.com", events: ["message.inbound"] }))).status, 400);
	const malformed = new Request(`https://mail.example${base}/${hook.id}`, { method: "PATCH", headers: { Authorization: `Bearer ${admin.key}`, "X-Tarle-Admin-Token": admin.adminToken }, body: "{" });
	assert.equal((await m.webhookV1.PATCH(malformed, idParams(hook.id))).status, 400);

	assert.equal((await m.webhookV1.GET(v1(admin, `${base}/wh_missing`), idParams("wh_missing"))).status, 404);
	assert.equal((await m.webhookTestV1.POST(v1(admin, `${base}/wh_missing/test`, "POST"), idParams("wh_missing"))).status, 404);
	assert.equal((await m.deliveriesV1.GET(v1(admin, `${base}/wh_missing/deliveries`), idParams("wh_missing"))).status, 404);
	assert.equal((await m.deliveriesV1.GET(v1(admin, `${base}/${hook.id}/deliveries`), idParams(hook.id))).status, 200);
	const retry = await m.retryV1.POST(v1(admin, `${base}/${hook.id}/deliveries/dl_missing/retry`, "POST"), { params: Promise.resolve({ id: hook.id, deliveryId: "dl_missing" }) });
	assert.equal(retry.status, 404);

	const deleted = await m.webhookV1.DELETE(v1(admin, `${base}/${hook.id}`, "DELETE"), idParams(hook.id));
	assert.deepEqual(await json(deleted), { ok: true });
	assert.equal(f.sql.prepare("SELECT COUNT(*) AS n FROM webhooks WHERE id = ?").get(hook.id).n, 0);
	assert.equal((await m.webhookV1.DELETE(v1(admin, `${base}/${hook.id}`, "DELETE"), idParams(hook.id))).status, 404);
});

test("webhook deliveries are listed with a payload preview and filtered by status", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const base = "/api/v1/admin/system/webhooks";
	const { id } = await json(await m.webhooksV1.POST(v1(admin, base, "POST", { url: "https://hooks.example.com/tarle", events: ["message.inbound"], maxAttempts: 4 })));
	const insert = f.sql.prepare("INSERT INTO webhook_deliveries (id, webhook_id, event_type, payload, status, attempts, created_at) VALUES (?, ?, 'email.received', ?, ?, 1, ?)");
	insert.run("d1", id, "x".repeat(5000), "delivered", 100);
	insert.run("d2", id, "{}", "failed", 200);
	const all = await json(await m.deliveriesV1.GET(v1(admin, `${base}/${id}/deliveries`), idParams(id)));
	assert.deepEqual(all.deliveries.map((entry) => entry.id), ["d2", "d1"]);
	assert.equal(all.deliveries[1].payload.length, 2000);
	assert.equal(all.deliveries[0].maxAttempts, 4);
	const failed = await json(await m.deliveriesV1.GET(v1(admin, `${base}/${id}/deliveries?status=failed`), idParams(id)));
	assert.deepEqual(failed.deliveries.map((entry) => entry.id), ["d2"]);
	const list = await json(await m.webhooksV1.GET(v1(admin, base)));
	assert.deepEqual(list.webhooks[0].stats, { total: 2, delivered: 1, failing: 1, pending: 0, lastAttemptAt: null });
});

test("backups: list, create, delete; restore and download do not exist on v1", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const session = await f.session("admin");
	const base = "/api/v1/admin/system/backups";

	const empty = await json(await m.backupsV1.GET(v1(admin, base)));
	assert.deepEqual(empty.backups, []);
	assert.deepEqual(empty.configuration, { configured: true, missing: [] });

	const created = await m.backupsV1.POST(v1(admin, base, "POST"));
	assert.equal(created.status, 200);
	const { backupId } = await json(created);
	const listed = await json(await m.backupsV1.GET(v1(admin, base)));
	assert.equal(listed.backups.length, 1);
	assert.equal(listed.backups[0].id, backupId);
	assert.equal(listed.backups[0].status, "completed");
	assert.equal(listed.backups[0].trigger, "manual");
	assert.equal(listed.backups[0].createdByUserId, "admin");
	assert.equal(f.env.BUCKET.objects.size, 1);
	assert.deepEqual(listed, await json(await m.backupsWeb.GET(web(session, "/api/backups"))));

	// A backup in progress is not deleted.
	f.sql.prepare("INSERT INTO backups (id, trigger, status, created_at) VALUES ('running', 'manual', 'running', 1)").run();
	assert.equal((await m.backupV1.DELETE(v1(admin, `${base}/running`, "DELETE"), idParams("running"))).status, 409);
	assert.equal(f.sql.prepare("SELECT COUNT(*) AS n FROM backups WHERE id = 'running'").get().n, 1);

	assert.deepEqual(await json(await m.backupV1.DELETE(v1(admin, `${base}/${backupId}`, "DELETE"), idParams(backupId))), { ok: true });
	assert.equal(f.env.BUCKET.objects.size, 0);
	assert.equal((await m.backupV1.DELETE(v1(admin, `${base}/${backupId}`, "DELETE"), idParams(backupId))).status, 404);

	// No restore, no download, no settings write: there is no handler and no route file for them.
	const folder = join(root, "src/app/api/v1/admin/system/backups");
	assert.deepEqual(readdirSync(folder).sort(), ["[id]", "route.ts"]);
	assert.deepEqual(readdirSync(join(folder, "[id]")), ["route.ts"]);
	assert.equal(existsSync(join(folder, "restore")), false);
	assert.deepEqual(Object.keys(m.backupsV1).sort(), ["GET", "POST"]);
	assert.deepEqual(Object.keys(m.backupV1), ["DELETE"]);
});

test("branding is readable; changing it is not a v1 route", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	const response = await m.brandingV1.GET(v1(admin, "/api/v1/admin/system/branding"));
	assert.equal(response.status, 200);
	assert.equal(response.headers.get("cache-control"), "no-store");
	const branding = await json(response);
	assert.equal(typeof branding.appName, "string");
	assert.equal(typeof branding.canCustomizeBranding, "boolean");
	assert.deepEqual(Object.keys(m.brandingV1), ["GET"]);
});

test("an admin demoted after sign-in loses access on the next request", async (t) => {
	const f = await createFixture(t);
	const admin = await f.admin("admin");
	assert.equal((await m.generalV1.GET(v1(admin, "/api/v1/admin/system/general"))).status, 200);
	f.sql.prepare("UPDATE users SET role = 'user' WHERE id = 'admin'").run();
	assert.equal((await m.generalV1.GET(v1(admin, "/api/v1/admin/system/general"))).status, 403);
});
