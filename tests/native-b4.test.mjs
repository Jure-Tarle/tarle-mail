import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "node_modules", "native-b4-test-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The v1 settings routes and the web routes they share logic with run for real against an in-memory
// SQLite database. Only the environment lookup is stubbed.
await build({
	stdin: {
		contents: `
			export * as mailboxV1 from "./src/app/api/v1/settings/mailboxes/[id]/route.ts";
			export * as rulesV1 from "./src/app/api/v1/settings/routing-rules/route.ts";
			export * as ruleV1 from "./src/app/api/v1/settings/routing-rules/[id]/route.ts";
			export * as orderV1 from "./src/app/api/v1/settings/mailboxes/order/route.ts";
			export * as colorsV1 from "./src/app/api/v1/settings/mailboxes/colors/route.ts";
			export * as prefsV1 from "./src/app/api/v1/settings/mailboxes/preferences/route.ts";
			export * as devicesV1 from "./src/app/api/v1/settings/devices/route.ts";
			export * as deviceV1 from "./src/app/api/v1/settings/devices/[id]/route.ts";
			export * as spamV1 from "./src/app/api/v1/settings/spam/route.ts";
			export * as composeV1 from "./src/app/api/v1/settings/compose/route.ts";
			export * as profileV1 from "./src/app/api/v1/settings/profile/route.ts";
			export * as timeZoneV1 from "./src/app/api/v1/settings/time-zone/route.ts";
			export * as policyV1 from "./src/app/api/v1/settings/attachment-policy/route.ts";
			export * as remoteImagesV1 from "./src/app/api/v1/remote-images/route.ts";
			export * as mailboxWeb from "./src/app/api/mailboxes/[id]/route.ts";
			export * as rulesWeb from "./src/app/api/routing-rules/route.ts";
			export * as spamWeb from "./src/app/api/settings/spam/route.ts";
			export { createDeviceKey } from "./src/lib/auth/device-keys.ts";
			export { createSession } from "./src/lib/auth/session.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "native-b4-entry.ts",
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
					"@/lib/cloudflare": "export function getEnv() { return globalThis.nativeB4Env; }",
				};
				builder.onResolve({ filter: /^(next\/server|@\/lib\/cloudflare)$/ }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({ contents: stubs[args.path], loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const m = await import(pathToFileURL(join(outDir, "entry.mjs")).href);
const ctx = (id) => ({ params: Promise.resolve({ id }) });

async function createFixture(t) {
	m.clearApiKeyVerificationCache();
	const database = new m.SqliteDatabase(":memory:");
	t.after(() => {
		database.db.close();
		m.clearApiKeyVerificationCache();
		delete globalThis.nativeB4Env;
	});
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	const sql = database.db;
	const insertUser = sql.prepare("INSERT INTO users (id, email, name, password_hash, role, is_primary_admin, can_manage_mailboxes, created_at) VALUES (?, ?, ?, 'x', ?, ?, 1, 1)");
	insertUser.run("admin", "admin@one.test", "Admin", "admin", 1);
	insertUser.run("member", "member@one.test", "Member", "user", 0);
	insertUser.run("other", "other@one.test", "Other", "user", 0);
	sql.prepare("INSERT INTO domains (id, user_id, hostname, zone_id, status, created_at) VALUES ('d1', 'admin', 'one.test', 'manual', 'active', 1)").run();
	const insertMailbox = sql.prepare("INSERT INTO mailboxes (id, user_id, domain_id, local_part, type, created_at) VALUES (?, ?, 'd1', ?, ?, 1)");
	insertMailbox.run("m-main", "member", "member", "personal");
	insertMailbox.run("m-work", "member", "work", "personal");
	insertMailbox.run("m-shared", "admin", "team", "shared");
	insertMailbox.run("m-other", "other", "other", "personal");
	sql.prepare("INSERT INTO mailbox_access (id, mailbox_id, user_id, permission, created_at) VALUES ('ma1', 'm-shared', 'member', 'read_only', 1)").run();
	const env = { DB: database };
	globalThis.nativeB4Env = env;
	let counter = 0;
	return {
		sql,
		env,
		/** A device key with the scopes, optionally limited to mailboxes; returns the secret. */
		async key(userId, scopes, mailboxIds) {
			const { id, key } = await m.createDeviceKey(env, userId, `Phone ${(counter += 1)}`, scopes);
			if (mailboxIds) {
				sql.prepare("UPDATE api_keys SET mailbox_scope_enabled = 1 WHERE id = ?").run(id);
				for (const mailboxId of mailboxIds) sql.prepare("INSERT INTO mcp_key_mailboxes (key_id, mailbox_id) VALUES (?, ?)").run(id, mailboxId);
			}
			return { id, key };
		},
		session: (userId) => m.createSession(env, userId),
	};
}

const call = (secret, path, method = "GET", body) =>
	new Request(`https://mail.example${path}`, {
		method,
		headers: { ...(secret ? { Authorization: `Bearer ${secret}` } : {}), "Content-Type": "application/json" },
		...(body === undefined ? {} : { body: JSON.stringify(body) }),
	});
const column = (sql, id, name) => sql.prepare(`SELECT ${name} AS value FROM mailboxes WHERE id = ?`).get(id).value;

test("signature and auto-reply: same stored result as the web route", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("member", ["jmap", "settings"]);
	const session = await f.session("member");
	const body = { signature: "  <p>Best,<br>Member</p><script>alert(1)</script>  ", autoReplyEnabled: true, autoReplySubject: "  ", autoReplyBody: "  Away until Monday  " };

	const native = await m.mailboxV1.PATCH(call(key, "/api/v1/settings/mailboxes/m-main", "PATCH", body), ctx("m-main"));
	assert.equal(native.status, 200);
	const web = await m.mailboxWeb.PATCH(call(session, "/api/mailboxes/m-work", "PATCH", body), ctx("m-work"));
	assert.equal(web.status, 200);

	for (const field of ["signature", "auto_reply_enabled", "auto_reply_subject", "auto_reply_body"]) {
		assert.equal(column(f.sql, "m-main", field), column(f.sql, "m-work", field), field);
	}
	assert.equal(column(f.sql, "m-main", "signature"), "<p>Best,<br>Member</p><script>alert(1)</script>");
	assert.equal(column(f.sql, "m-main", "auto_reply_enabled"), 1);
	assert.equal(column(f.sql, "m-main", "auto_reply_subject"), "Out of office");
	assert.equal(column(f.sql, "m-main", "auto_reply_body"), "Away until Monday");
	const nativeBody = (await native.json()).mailbox;
	const webBody = (await web.json()).mailbox;
	assert.equal(nativeBody.signature, webBody.signature);
	assert.equal(nativeBody.permission, "full_access");
});

test("the native PATCH takes only name, signature and auto-reply", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("admin", ["jmap", "settings"]);
	for (const field of [{ storageLimitGb: 5 }, { dailySendLimit: 10 }, { useAllDomains: true }]) {
		const response = await m.mailboxV1.PATCH(call(key, "/api/v1/settings/mailboxes/m-shared", "PATCH", { signature: "x", ...field }), ctx("m-shared"));
		assert.equal(response.status, 400, JSON.stringify(field));
	}
	assert.equal(column(f.sql, "m-shared", "signature"), null);
	assert.equal(column(f.sql, "m-shared", "storage_limit_bytes"), null);
	assert.equal((await m.mailboxV1.PATCH(call(key, "/api/v1/settings/mailboxes/m-shared", "PATCH", "not an object"), ctx("m-shared"))).status, 400);
});

test("routing rule create, list, update and delete", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("member", ["jmap", "settings"]);
	const rule = { mailboxId: "m-main", matchField: "title", matchOperator: "contains", matchValue: " newsletter ", destination: "trash", priority: 2 };
	const created = await m.rulesV1.POST(call(key, "/api/v1/settings/routing-rules", "POST", rule));
	assert.equal(created.status, 200);
	const { id } = await created.json();
	const stored = f.sql.prepare("SELECT * FROM routing_rules WHERE id = ?").get(id);
	assert.deepEqual({ scope: stored.scope, action: stored.action, match_value: stored.match_value, mailbox_id: stored.mailbox_id, user_id: stored.user_id, priority: stored.priority }, { scope: "mailbox", action: "trash", match_value: "newsletter", mailbox_id: "m-main", user_id: "member", priority: 2 });

	const listed = await (await m.rulesV1.GET(call(key, "/api/v1/settings/routing-rules?mailboxId=m-main"))).json();
	assert.deepEqual(listed.rules.map((row) => row.id), [id]);

	const updated = await m.ruleV1.PATCH(call(key, `/api/v1/settings/routing-rules/${id}`, "PATCH", { ...rule, destination: "spam" }), ctx(id));
	assert.equal(updated.status, 200);
	assert.equal(f.sql.prepare("SELECT action FROM routing_rules WHERE id = ?").get(id).action, "spam");
	assert.equal((await m.ruleV1.DELETE(call(key, `/api/v1/settings/routing-rules/${id}`, "DELETE"), ctx(id))).status, 200);
	assert.equal(f.sql.prepare("SELECT COUNT(*) AS n FROM routing_rules").get().n, 0);
});

test("a forwarding rule on message content is refused like on the web", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("member", ["settings"]);
	const response = await m.rulesV1.POST(call(key, "/api/v1/settings/routing-rules", "POST", { mailboxId: "m-main", matchField: "content", matchValue: "x", destination: "forward", forwardTo: "a@b.test" }));
	assert.equal(response.status, 400);
	assert.equal(f.sql.prepare("SELECT COUNT(*) AS n FROM routing_rules").get().n, 0);
});

test("a key without the settings scope gets 403 on every settings route, no key gets 401", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("member", ["jmap", "contacts"]);
	const probes = [
		() => m.mailboxV1.PATCH(call(key, "/x", "PATCH", { signature: "x" }), ctx("m-main")),
		() => m.mailboxV1.GET(call(key, "/x"), ctx("m-main")),
		() => m.rulesV1.POST(call(key, "/x", "POST", {})),
		() => m.rulesV1.GET(call(key, "/x?mailboxId=m-main")),
		() => m.ruleV1.DELETE(call(key, "/x", "DELETE"), ctx("r")),
		() => m.orderV1.PUT(call(key, "/x", "PUT", { mailboxIds: [] })),
		() => m.colorsV1.PUT(call(key, "/x", "PUT", { mailboxId: "m-main", color: null })),
		() => m.prefsV1.GET(call(key, "/x")),
		() => m.devicesV1.GET(call(key, "/x")),
		() => m.deviceV1.DELETE(call(key, "/x", "DELETE"), ctx("k")),
		() => m.spamV1.PATCH(call(key, "/x", "PATCH", { enabled: false })),
		() => m.composeV1.GET(call(key, "/x")),
		() => m.profileV1.GET(call(key, "/x")),
		() => m.timeZoneV1.PATCH(call(key, "/x", "PATCH", { timeZone: "UTC" })),
		() => m.policyV1.GET(call(key, "/x")),
	];
	for (const [index, probe] of probes.entries()) assert.equal((await probe()).status, 403, `probe ${index}`);
	assert.equal(f.sql.prepare("SELECT spam_protection_enabled AS v FROM users WHERE id = 'member'").get().v, 1);
	assert.equal((await m.spamV1.GET(call(null, "/x"))).status, 401);
	assert.equal((await m.spamV1.GET(call("tm_notakey", "/x"))).status, 401);
});

test("a mailbox without canManage is 404 for mailbox settings and routing rules, like on the web", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("member", ["settings"]);
	const session = await f.session("member");
	// read-only delegate of m-shared: may read, may not manage. m-other belongs to someone else.
	assert.equal((await m.mailboxV1.GET(call(key, "/x"), ctx("m-shared"))).status, 200);
	for (const id of ["m-shared", "m-other"]) {
		const native = await m.mailboxV1.PATCH(call(key, "/x", "PATCH", { signature: "hijack" }), ctx(id));
		const web = await m.mailboxWeb.PATCH(call(session, "/x", "PATCH", { signature: "hijack" }), ctx(id));
		assert.equal(native.status, 404, id);
		assert.equal(web.status, native.status, id);
		const rule = { mailboxId: id, matchValue: "x", destination: "trash" };
		assert.equal((await m.rulesV1.POST(call(key, "/x", "POST", rule))).status, 404, id);
		assert.equal((await m.rulesWeb.POST(call(session, "/x", "POST", rule))).status, 404, id);
		assert.equal((await m.rulesV1.GET(call(key, `/x?mailboxId=${id}`))).status, 404, id);
		assert.equal(column(f.sql, id, "signature"), null, id);
	}
	assert.equal((await m.mailboxV1.GET(call(key, "/x"), ctx("m-other"))).status, 404);
});

test("a mailbox-restricted key reaches only its mailboxes", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("member", ["settings"], ["m-work"]);
	assert.equal((await m.mailboxV1.PATCH(call(key, "/x", "PATCH", { signature: "ok" }), ctx("m-work"))).status, 200);
	assert.equal(column(f.sql, "m-work", "signature"), "ok");
	assert.equal((await m.mailboxV1.PATCH(call(key, "/x", "PATCH", { signature: "no" }), ctx("m-main"))).status, 404);
	assert.equal((await m.mailboxV1.GET(call(key, "/x"), ctx("m-main"))).status, 404);
	assert.equal(column(f.sql, "m-main", "signature"), null);

	const rule = { matchValue: "x", destination: "trash" };
	assert.equal((await m.rulesV1.POST(call(key, "/x", "POST", { ...rule, mailboxId: "m-main" }))).status, 404);
	assert.equal((await m.rulesV1.GET(call(key, "/x?mailboxId=m-main"))).status, 404);
	const created = await (await m.rulesV1.POST(call(key, "/x", "POST", { ...rule, mailboxId: "m-work" }))).json();
	assert.ok(created.id);
	// a rule on a mailbox outside the key is invisible to it, even by id
	const open = await f.key("member", ["settings"]);
	const outside = await (await m.rulesV1.POST(call(open.key, "/x", "POST", { ...rule, mailboxId: "m-main" }))).json();
	assert.equal((await m.ruleV1.PATCH(call(key, "/x", "PATCH", { ...rule, mailboxId: "m-main" }), ctx(outside.id))).status, 404);
	assert.equal((await m.ruleV1.DELETE(call(key, "/x", "DELETE"), ctx(outside.id))).status, 404);
	assert.equal(f.sql.prepare("SELECT COUNT(*) AS n FROM routing_rules WHERE id = ?").get(outside.id).n, 1);

	assert.equal((await m.colorsV1.PUT(call(key, "/x", "PUT", { mailboxId: "m-main", color: "#ff0000" }))).status, 404);
	assert.equal((await m.colorsV1.PUT(call(key, "/x", "PUT", { mailboxId: "m-work", color: "#FF0000" }))).status, 200);
	// order: ids outside the key are dropped, and the unrestricted order outside the key survives
	await m.orderV1.PUT(call(open.key, "/x", "PUT", { mailboxIds: ["m-main", "m-shared", "m-work"] }));
	const saved = await (await m.orderV1.PUT(call(key, "/x", "PUT", { mailboxIds: ["m-main", "m-work"] }))).json();
	assert.deepEqual(saved.mailboxIds, ["m-work"]);
	assert.deepEqual(JSON.parse(f.sql.prepare("SELECT mailbox_ids AS v FROM user_mailbox_order WHERE user_id = 'member'").get().v), ["m-work", "m-main", "m-shared"]);
	assert.deepEqual(await (await m.prefsV1.GET(call(key, "/x"))).json(), { mailboxIds: ["m-work"], colors: { "m-work": "#ff0000" } });
});

test("devices: list own, revoke own, another user's device is 404 and survives", async (t) => {
	const f = await createFixture(t);
	const mine = await f.key("member", ["jmap", "settings"]);
	const second = await f.key("member", ["jmap"]);
	const foreign = await f.key("other", ["jmap", "settings"]);

	const listed = await (await m.devicesV1.GET(call(mine.key, "/x"))).json();
	assert.deepEqual(listed.devices.map((device) => device.id).sort(), [mine.id, second.id].sort());
	assert.equal(listed.devices.some((device) => "keyHash" in device || "key" in device), false);

	const denied = await m.deviceV1.DELETE(call(mine.key, "/x", "DELETE"), ctx(foreign.id));
	assert.equal(denied.status, 404);
	assert.equal(f.sql.prepare("SELECT COUNT(*) AS n FROM api_keys WHERE id = ?").get(foreign.id).n, 1);

	assert.equal((await m.deviceV1.DELETE(call(mine.key, "/x", "DELETE"), ctx(second.id))).status, 200);
	assert.equal(f.sql.prepare("SELECT COUNT(*) AS n FROM api_keys WHERE id = ?").get(second.id).n, 0);
	assert.equal((await m.deviceV1.DELETE(call(mine.key, "/x", "DELETE"), ctx(second.id))).status, 404);
});

test("user settings: spam parity with the web route, compose and time zone", async (t) => {
	const f = await createFixture(t);
	const { key } = await f.key("member", ["settings"]);
	const session = await f.session("member");
	assert.deepEqual(await (await m.spamV1.GET(call(key, "/x"))).json(), await (await m.spamWeb.GET(call(session, "/x"))).json());
	assert.deepEqual(await (await m.spamV1.PATCH(call(key, "/x", "PATCH", { enabled: false }))).json(), { enabled: false });
	assert.deepEqual(await (await m.spamWeb.GET(call(session, "/x"))).json(), { enabled: false });
	assert.equal((await m.spamV1.PATCH(call(key, "/x", "PATCH", { enabled: "yes" }))).status, 400);

	assert.equal((await m.composeV1.PATCH(call(key, "/x", "PATCH", { undoSendSeconds: 7 }))).status, 400);
	assert.equal((await m.composeV1.PATCH(call(key, "/x", "PATCH", { undoSendSeconds: 15 }))).status, 200);
	assert.equal((await (await m.composeV1.GET(call(key, "/x"))).json()).undoSendSeconds, 15);

	assert.equal((await m.timeZoneV1.PATCH(call(key, "/x", "PATCH", { timeZone: "Not/AZone" }))).status, 400);
	assert.deepEqual(await (await m.timeZoneV1.PATCH(call(key, "/x", "PATCH", { timeZone: "Europe/Berlin" }))).json(), { timeZone: "Europe/Berlin" });
	assert.equal(f.sql.prepare("SELECT time_zone AS v FROM users WHERE id = 'member'").get().v, "Europe/Berlin");

	const policy = await (await m.policyV1.GET(call(key, "/x"))).json();
	assert.equal(typeof policy.maxMb, "number");
	assert.equal(typeof policy.cloudThresholdBytes, "number");
	const profile = await (await m.profileV1.GET(call(key, "/x"))).json();
	assert.equal(profile.user.email, "member@one.test");
});

test("remote-images: jmap scope is enough, SSRF targets and non-http are refused", async (t) => {
	const f = await createFixture(t);
	const jmap = await f.key("member", ["jmap"]);
	const images = (secret, url) => m.remoteImagesV1.GET(call(secret, `/api/v1/remote-images${url === undefined ? "" : `?url=${encodeURIComponent(url)}`}`));
	assert.equal((await images(null, "https://cdn.example/a.png")).status, 401);
	const refused = [
		undefined,
		"",
		"ftp://cdn.example/a.png",
		"file:///etc/passwd",
		"javascript:alert(1)",
		"http://127.0.0.1/a.png",
		"http://10.0.0.5/a.png",
		"http://169.254.169.254/latest/meta-data",
		"http://[::1]/a.png",
		"http://localhost/a.png",
		"http://printer.local/a.png",
		"http://127.0.0.1.nip.io/a.png",
		"https://user:pass@cdn.example/a.png",
		"https://cdn.example:8443/a.png",
		"https://mail.example/api/v1/me",
	];
	for (const url of refused) {
		const response = await images(jmap.key, url);
		assert.equal(response.status, 400, String(url));
		assert.equal(response.headers.get("Cache-Control"), "no-store");
	}
});
