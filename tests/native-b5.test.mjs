import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "node_modules", "native-b5-test-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The v1 contact routes and the web routes they share logic with run for real against an in-memory
// SQLite database. Only the environment lookup is stubbed.
await build({
	stdin: {
		contents: `
			export * as contactsV1 from "./src/app/api/v1/contacts/route.ts";
			export * as searchV1 from "./src/app/api/v1/contacts/search/route.ts";
			export * as blockV1 from "./src/app/api/v1/contacts/block/route.ts";
			export * as avatarV1 from "./src/app/api/v1/contacts/avatar/route.ts";
			export * as contactsWeb from "./src/app/api/contacts/route.ts";
			export * as blockWeb from "./src/app/api/contacts/block/route.ts";
			export * as avatarWeb from "./src/app/api/contacts/avatar/route.ts";
			export { createDeviceKey } from "./src/lib/auth/device-keys.ts";
			export { createSession } from "./src/lib/auth/session.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "native-b5-entry.ts",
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
					"@/lib/cloudflare": "export function getEnv() { return globalThis.nativeB5Env; }",
				};
				builder.onResolve({ filter: /^(next\/server|@\/lib\/cloudflare)$/ }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({ contents: stubs[args.path], loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const m = await import(pathToFileURL(join(outDir, "entry.mjs")).href);

async function createFixture(t) {
	m.clearApiKeyVerificationCache();
	const realFetch = globalThis.fetch;
	// Creating a contact looks up a Gravatar; no network in tests.
	globalThis.fetch = async () => new Response("", { status: 404 });
	const database = new m.SqliteDatabase(":memory:");
	t.after(() => {
		globalThis.fetch = realFetch;
		database.db.close();
		m.clearApiKeyVerificationCache();
		delete globalThis.nativeB5Env;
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
	insertMailbox.run("m-other", "other", "other", "personal");
	const objects = new Map();
	const bucket = {
		get: async (key) => (objects.has(key) ? { body: objects.get(key), httpEtag: '"e"', httpMetadata: { contentType: "image/webp" } } : null),
		put: async (key, value) => void objects.set(key, value),
		delete: async (key) => void objects.delete(key),
		head: async () => null,
	};
	const env = { DB: database, BUCKET: bucket };
	globalThis.nativeB5Env = env;
	let counter = 0;
	return {
		sql,
		objects,
		/** A device key with the scopes, optionally limited to mailboxes; returns the secret. */
		async key(userId, scopes, mailboxIds) {
			const { id, key } = await m.createDeviceKey(env, userId, `Phone ${(counter += 1)}`, scopes);
			if (mailboxIds) {
				sql.prepare("UPDATE api_keys SET mailbox_scope_enabled = 1 WHERE id = ?").run(id);
				for (const mailboxId of mailboxIds) sql.prepare("INSERT INTO mcp_key_mailboxes (key_id, mailbox_id) VALUES (?, ?)").run(id, mailboxId);
			}
			return key;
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
const stored = (sql, userId, email) => sql.prepare("SELECT email, display_name, source, blocked, avatar_key FROM contacts WHERE user_id = ? AND email = ?").get(userId, email);
const strip = (contact) => ({ ...contact, id: undefined, createdAt: undefined }); // ids and timestamps differ between the two runs

test("create, read, update, delete: v1 and the web route store and answer the same", async (t) => {
	const f = await createFixture(t);
	const key = await f.key("member", ["jmap", "contacts"]);
	const session = await f.session("member");
	const q = (mailboxId, address, extra = "") => `?mailboxId=${mailboxId}&address=${encodeURIComponent(address)}${extra}`;
	const run = async (api, secret, mailboxId, address) => {
		const base = api === "v1" ? "/api/v1/contacts" : "/api/contacts";
		const route = api === "v1" ? m.contactsV1 : m.contactsWeb;
		const out = {};
		out.create = await route.POST(call(secret, base, "POST", { mailboxId, address, displayName: "  Ada Lovelace  " }));
		out.patch = await route.PATCH(call(secret, base, "PATCH", { mailboxId, address, displayName: "Ada L." }));
		out.get = await route.GET(call(secret, base + q(mailboxId, address)));
		out.list = await route.GET(call(secret, `${base}?mailboxId=${mailboxId}`));
		out.delete = await route.DELETE(call(secret, base + q(mailboxId, address)));
		out.afterDelete = await route.GET(call(secret, base + q(mailboxId, address)));
		return out;
	};
	// The same mailbox owner and different addresses, so one run does not see the other's rows.
	const native = await run("v1", key, "m-main", "ada@x.test");
	const web = await run("web", session, "m-work", "ada2@x.test");
	for (const step of Object.keys(native)) {
		assert.equal(native[step].status, 200, `v1 ${step}`);
		assert.equal(web[step].status, 200, `web ${step}`);
	}
	const nativeBodies = {};
	const webBodies = {};
	for (const step of Object.keys(native)) {
		nativeBodies[step] = await native[step].json();
		webBodies[step] = await web[step].json();
	}
	for (const step of ["create", "patch", "get"]) {
		assert.deepEqual(strip(nativeBodies[step].contact), { ...strip(webBodies[step].contact), email: "ada@x.test" }, step);
	}
	assert.equal(nativeBodies.create.contact.displayName, "Ada Lovelace");
	assert.equal(nativeBodies.patch.contact.displayName, "Ada L.");
	assert.equal(nativeBodies.patch.contact.source, "manual");
	assert.equal(nativeBodies.list.contacts.length, 1);
	assert.equal(nativeBodies.list.contacts[0].email, "ada@x.test");
	assert.deepEqual(nativeBodies.delete, { ok: true });
	assert.equal(nativeBodies.afterDelete.contact.source, null);
	assert.equal(stored(f.sql, "member", "ada@x.test"), undefined);

	// Validation answers like the web route.
	for (const body of [{ mailboxId: "m-main", address: "not-an-address" }, { address: "a@x.test" }, { mailboxId: "m-main", address: "a@x.test", displayName: "x".repeat(101) }]) {
		const a = await m.contactsV1.POST(call(key, "/api/v1/contacts", "POST", body));
		const b = await m.contactsWeb.POST(call(session, "/api/contacts", "POST", body));
		assert.equal(a.status, 400);
		assert.deepEqual(await a.json(), await b.json());
	}
	assert.equal((await m.contactsV1.POST(call(key, "/api/v1/contacts", "POST", undefined))).status, 400);
	assert.equal((await m.contactsV1.PATCH(call(key, "/api/v1/contacts", "PATCH", { mailboxId: "m-main", address: "a@x.test", displayName: "" }))).status, 400);
});

test("401 without a key, 403 without the contacts scope", async (t) => {
	const f = await createFixture(t);
	const noScope = await f.key("member", ["jmap"]);
	const routes = [
		["GET", "/api/v1/contacts?mailboxId=m-main", m.contactsV1.GET],
		["POST", "/api/v1/contacts", m.contactsV1.POST],
		["PATCH", "/api/v1/contacts", m.contactsV1.PATCH],
		["DELETE", "/api/v1/contacts?mailboxId=m-main&address=a@x.test", m.contactsV1.DELETE],
		["GET", "/api/v1/contacts/search?mailboxId=m-main&q=a", m.searchV1.GET],
		["POST", "/api/v1/contacts/block", m.blockV1.POST],
		["DELETE", "/api/v1/contacts/block?mailboxId=m-main&address=a@x.test", m.blockV1.DELETE],
		["GET", "/api/v1/contacts/avatar?mailboxId=m-main&address=a@x.test", m.avatarV1.GET],
	];
	for (const [method, path, handler] of routes) {
		const body = method === "POST" || method === "PATCH" ? {} : undefined;
		assert.equal((await handler(call(undefined, path, method, body))).status, 401, `${method} ${path} without key`);
		assert.equal((await handler(call("ep_wrong", path, method, body))).status, 401, `${method} ${path} wrong key`);
		const denied = await handler(call(noScope, path, method, body));
		assert.equal(denied.status, 403, `${method} ${path} without scope`);
		assert.deepEqual(await denied.json(), { error: "Forbidden" });
	}
});

test("another user's contacts are neither visible nor editable", async (t) => {
	const f = await createFixture(t);
	f.sql.prepare("INSERT INTO contacts (id, user_id, email, display_name, source, created_at) VALUES ('c-o', 'other', 'secret@x.test', 'Secret Person', 'manual', 1)").run();
	const key = await f.key("member", ["jmap", "contacts"]);
	const other = "mailboxId=m-other";

	assert.equal((await m.contactsV1.GET(call(key, `/api/v1/contacts?${other}`))).status, 404);
	assert.equal((await m.contactsV1.GET(call(key, `/api/v1/contacts?${other}&address=secret@x.test`))).status, 404);
	assert.equal((await m.searchV1.GET(call(key, `/api/v1/contacts/search?${other}&q=sec`))).status, 404);
	assert.equal((await m.contactsV1.POST(call(key, "/api/v1/contacts", "POST", { mailboxId: "m-other", address: "new@x.test" }))).status, 404);
	assert.equal((await m.contactsV1.PATCH(call(key, "/api/v1/contacts", "PATCH", { mailboxId: "m-other", address: "secret@x.test", displayName: "Hacked" }))).status, 404);
	assert.equal((await m.contactsV1.DELETE(call(key, `/api/v1/contacts?${other}&address=secret@x.test`, "DELETE"))).status, 404);
	assert.equal((await m.blockV1.POST(call(key, "/api/v1/contacts/block", "POST", { mailboxId: "m-other", address: "secret@x.test" }))).status, 404);
	assert.equal((await m.blockV1.DELETE(call(key, `/api/v1/contacts/block?${other}&address=secret@x.test`, "DELETE"))).status, 404);
	assert.equal((await m.avatarV1.GET(call(key, `/api/v1/contacts/avatar?${other}&address=secret@x.test`))).status, 404);

	// Naming the member's own mailbox does not reveal the other user's rows either.
	const own = await (await m.searchV1.GET(call(key, "/api/v1/contacts/search?mailboxId=m-main&q=sec"))).json();
	assert.deepEqual(own.contacts, []);
	assert.equal(stored(f.sql, "other", "secret@x.test").display_name, "Secret Person");
	assert.equal(stored(f.sql, "other", "new@x.test"), undefined);
	assert.equal(f.sql.prepare("SELECT count(*) AS n FROM contacts WHERE user_id = 'member'").get().n, 0);
});

test("a key limited to mailboxes cannot reach contacts through other mailboxes", async (t) => {
	const f = await createFixture(t);
	const limited = await f.key("member", ["jmap", "contacts"], ["m-main"]);
	assert.equal((await m.contactsV1.POST(call(limited, "/api/v1/contacts", "POST", { mailboxId: "m-main", address: "ok@x.test" }))).status, 200);
	assert.equal((await m.contactsV1.POST(call(limited, "/api/v1/contacts", "POST", { mailboxId: "m-work", address: "no@x.test" }))).status, 404);
	assert.equal((await m.contactsV1.GET(call(limited, "/api/v1/contacts?mailboxId=m-work"))).status, 404);
	assert.equal((await m.searchV1.GET(call(limited, "/api/v1/contacts/search?mailboxId=m-work&q=o"))).status, 404);
	assert.equal((await m.contactsV1.PATCH(call(limited, "/api/v1/contacts", "PATCH", { mailboxId: "m-work", address: "ok@x.test", displayName: "N" }))).status, 404);
	assert.equal((await m.contactsV1.DELETE(call(limited, "/api/v1/contacts?mailboxId=m-work&address=ok@x.test", "DELETE"))).status, 404);
	assert.equal((await m.blockV1.POST(call(limited, "/api/v1/contacts/block", "POST", { mailboxId: "m-work", address: "ok@x.test" }))).status, 404);
	assert.equal((await m.avatarV1.GET(call(limited, "/api/v1/contacts/avatar?mailboxId=m-work&address=ok@x.test"))).status, 404);
	assert.equal((await m.contactsV1.GET(call(limited, "/api/v1/contacts?mailboxId=m-main"))).status, 200);
	assert.equal(stored(f.sql, "member", "no@x.test"), undefined);
});

function seed(f, rows) {
	const insert = f.sql.prepare("INSERT INTO contacts (id, user_id, email, display_name, source, blocked, created_at) VALUES (?, 'member', ?, ?, 'inbound', ?, 1)");
	f.sql.exec("BEGIN");
	rows.forEach(([email, name, blocked], index) => insert.run(`c${index}`, email, name, blocked ? 1 : 0));
	f.sql.exec("COMMIT");
}
const search = async (key, query, extra = "") => {
	const response = await m.searchV1.GET(call(key, `/api/v1/contacts/search?mailboxId=m-main&q=${encodeURIComponent(query)}${extra}`));
	assert.equal(response.status, 200);
	return (await response.json()).contacts;
};

test("search: prefix on address, name and name words; case-insensitive; limit honoured", async (t) => {
	const f = await createFixture(t);
	seed(f, [
		["anna@x.test", "Anna Meyer"],
		["bob@x.test", "Bob Annaberg"],
		["carl@annex.test", "Carl"],
		["dana@x.test", "Dana Smith"],
		["erin@x.test", "Erin M. Anders"],
		["mean@x.test", null],
		["pct@x.test", "100% Match"],
		["under@x.test", "a_b Person"],
		["axb@x.test", "axb Person"],
		["blocked@anna.test", "Blocked Anna", true],
	]);
	const key = await f.key("member", ["jmap", "contacts"]);
	const emails = (rows) => rows.map((row) => row.email);

	// "ann": Anna (name and address), Bob (the name word "Annaberg") and the blocked "anna.test" contact;
	// not Carl (only his domain contains it), not "mean" or Erin ("Anders").
	assert.deepEqual(emails(await search(key, "ann")), ["anna@x.test", "blocked@anna.test", "bob@x.test"]);
	assert.deepEqual(emails(await search(key, "ANNA")), ["anna@x.test", "blocked@anna.test", "bob@x.test"]);
	assert.deepEqual(emails(await search(key, "smi")), ["dana@x.test"]);
	assert.deepEqual(emails(await search(key, "mea")), ["mean@x.test"]);
	assert.deepEqual(emails(await search(key, "carl@")), ["carl@annex.test"]);
	assert.deepEqual(await search(key, "zzz"), []);
	// LIKE wildcards in the query are literal.
	assert.deepEqual(emails(await search(key, "100%")), ["pct@x.test"]);
	assert.deepEqual(emails(await search(key, "a_")), ["under@x.test"]);
	assert.deepEqual(emails(await search(key, "%")), []);
	// Same shape as the contacts listing, avatar key hidden, blocked flag kept for the app to filter.
	const [first] = await search(key, "anna@");
	assert.deepEqual(Object.keys(first).sort(), ["blocked", "createdAt", "displayName", "email", "hasAvatar", "id", "lastSeenAt", "remoteContentAllowed", "source", "userId"]);
	assert.equal((await search(key, "blocked"))[0].blocked, true);

	// Limit: default 20, explicit values, invalid values fall back, capped at 50.
	const many = Array.from({ length: 80 }, (_, i) => [`user${String(i).padStart(2, "0")}@many.test`, `User ${i}`]);
	f.sql.exec("DELETE FROM contacts");
	seed(f, many);
	assert.equal((await search(key, "user")).length, 20);
	assert.equal((await search(key, "user", "&limit=5")).length, 5);
	assert.equal((await search(key, "user", "&limit=0")).length, 20);
	assert.equal((await search(key, "user", "&limit=abc")).length, 20);
	assert.equal((await search(key, "user", "&limit=500")).length, 50);
	assert.equal((await m.searchV1.GET(call(key, "/api/v1/contacts/search?q=user"))).status, 400);
});

test("AC: search over 5000 contacts answers well under 300 ms", async (t) => {
	const f = await createFixture(t);
	const rows = Array.from({ length: 5000 }, (_, i) => [`person${i}@example${i % 50}.test`, `Given${i} Family${i % 97}`]);
	seed(f, rows);
	const key = await f.key("member", ["jmap", "contacts"]);
	const cases = ["pers", "given42", "family7", "no-such-prefix"];
	await search(key, "warm");
	const timings = [];
	for (const query of cases) {
		const start = performance.now();
		const results = await search(key, query);
		timings.push([query, performance.now() - start, results.length]);
	}
	const slowest = Math.max(...timings.map(([, ms]) => ms));
	t.diagnostic(`search timings (ms): ${timings.map(([q, ms, n]) => `${q}=${ms.toFixed(1)} (${n})`).join(", ")}`);
	assert.ok(slowest < 300, `slowest search took ${slowest.toFixed(1)} ms`);
	assert.equal(timings[0][2], 20);
	assert.ok(timings[1][2] >= 1);
	assert.equal(timings[3][2], 0);
});

test("block and unblock: rule and flag", async (t) => {
	const f = await createFixture(t);
	const key = await f.key("member", ["jmap", "contacts"]);
	const session = await f.session("member");
	const rule = (mailboxId, email) => f.sql.prepare("SELECT action, priority, mailbox_id FROM routing_rules WHERE id = ?").get(`block:${mailboxId}:${email}`);

	// Block: v1 and web produce the same contact and rule.
	const nativeBlock = await m.blockV1.POST(call(key, "/api/v1/contacts/block", "POST", { mailboxId: "m-main", address: "Spam <spam@x.test>" }));
	const webBlock = await m.blockWeb.POST(call(session, "/api/contacts/block", "POST", { mailboxId: "m-work", address: "Spam <spam@x.test>" }));
	assert.equal(nativeBlock.status, 200);
	assert.deepEqual(await nativeBlock.json(), await webBlock.json());
	assert.equal(stored(f.sql, "member", "spam@x.test").blocked, 1);
	assert.deepEqual(rule("m-main", "spam@x.test"), { action: "trash", priority: 100, mailbox_id: "m-main" });
	assert.deepEqual(rule("m-work", "spam@x.test"), { action: "trash", priority: 100, mailbox_id: "m-work" });
	assert.equal((await m.blockV1.POST(call(key, "/api/v1/contacts/block", "POST", { mailboxId: "m-main" }))).status, 400);

	// Unblock one mailbox: the other still blocks, so the flag stays.
	const first = await m.blockV1.DELETE(call(key, "/api/v1/contacts/block?mailboxId=m-main&address=spam@x.test", "DELETE"));
	assert.equal(first.status, 200);
	assert.equal(rule("m-main", "spam@x.test"), undefined);
	assert.ok(rule("m-work", "spam@x.test"));
	assert.equal((await first.json()).contact.blocked, true);
	// Unblock the last one: the flag clears.
	const second = await m.blockV1.DELETE(call(key, "/api/v1/contacts/block?mailboxId=m-work&address=spam@x.test", "DELETE"));
	assert.equal((await second.json()).contact.blocked, false);
	assert.equal(rule("m-work", "spam@x.test"), undefined);
	assert.equal(stored(f.sql, "member", "spam@x.test").blocked, 0);
	// Unblocking an unknown address is a harmless no-op; a missing parameter is 400.
	assert.equal((await m.blockV1.DELETE(call(key, "/api/v1/contacts/block?mailboxId=m-main&address=nobody@x.test", "DELETE"))).status, 200);
	assert.equal((await m.blockV1.DELETE(call(key, "/api/v1/contacts/block?mailboxId=m-main", "DELETE"))).status, 400);
});

test("avatar: same bytes and 404s as the web route", async (t) => {
	const f = await createFixture(t);
	const key = await f.key("member", ["jmap", "contacts"]);
	const session = await f.session("member");
	f.sql.prepare("INSERT INTO contacts (id, user_id, email, display_name, avatar_key, source, created_at) VALUES ('c1', 'member', 'pic@x.test', 'Pic', 'contact-avatars/member/pic%40x.test', 'manual', 1)").run();
	f.sql.prepare("INSERT INTO contacts (id, user_id, email, source, created_at) VALUES ('c2', 'member', 'nopic@x.test', 'manual', 1)").run();
	f.objects.set("contact-avatars/member/pic%40x.test", "image-bytes");

	const native = await m.avatarV1.GET(call(key, "/api/v1/contacts/avatar?mailboxId=m-main&address=pic@x.test"));
	const web = await m.avatarWeb.GET(call(session, "/api/contacts/avatar?mailboxId=m-main&address=pic@x.test"));
	assert.equal(native.status, 200);
	assert.equal(native.headers.get("Content-Type"), "image/webp");
	assert.equal(await native.text(), await web.text());
	assert.equal(native.headers.get("Cache-Control"), web.headers.get("Cache-Control"));
	for (const address of ["nopic@x.test", "unknown@x.test"]) {
		const response = await m.avatarV1.GET(call(key, `/api/v1/contacts/avatar?mailboxId=m-main&address=${address}`));
		assert.equal(response.status, 404);
	}
	assert.equal((await m.avatarV1.GET(call(key, "/api/v1/contacts/avatar?mailboxId=m-main"))).status, 404);
});
