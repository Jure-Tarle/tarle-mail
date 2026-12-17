import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-native-b3a-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The web routes and their /api/v1 counterparts run for real against an in-memory SQLite database,
// including sendEmail up to the outbound queue. Stubbed: the environment lookup, the web session
// lookup (the signed-in web user), the login rate limit, the activity log and the second factor.
await build({
	stdin: {
		contents: `
			export { POST as deviceLogin } from "./src/app/api/auth/device/route.ts";
			export { POST as webSnoozePost, DELETE as webSnoozeDelete } from "./src/app/api/messages/[messageId]/snooze/route.ts";
			export { POST as webReschedule } from "./src/app/api/messages/[messageId]/reschedule/route.ts";
			export { POST as webCancel } from "./src/app/api/messages/[messageId]/cancel-schedule/route.ts";
			export { GET as webMessages } from "./src/app/api/messages/route.ts";
			export { GET as webCounts } from "./src/app/api/messages/counts/route.ts";
			export { POST as v1SnoozePost, DELETE as v1SnoozeDelete } from "./src/app/api/v1/messages/[messageId]/snooze/route.ts";
			export { POST as v1Reschedule } from "./src/app/api/v1/messages/[messageId]/reschedule/route.ts";
			export { POST as v1Cancel } from "./src/app/api/v1/messages/[messageId]/cancel-schedule/route.ts";
			export { POST as v1SendNow } from "./src/app/api/v1/messages/[messageId]/send-now/route.ts";
			export { GET as v1Messages } from "./src/app/api/v1/messages/route.ts";
			export { GET as v1Counts } from "./src/app/api/v1/messages/counts/route.ts";
			export { GET as v1Scheduled } from "./src/app/api/v1/scheduled/route.ts";
			export { POST as v1Send } from "./src/app/api/v1/send/route.ts";
			export { hashPassword } from "./src/lib/auth/password.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "native-b3a-entry.ts",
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
					"@/lib/cloudflare": "export function getEnv() { return globalThis.nativeB3aState.env; }",
					"@/lib/auth/cookies": "export async function getCurrentUser() { return globalThis.nativeB3aState.webUser; }",
					"@/lib/auth/rate-limit": "export async function allowDeviceLoginAttempt() { return true; } export async function allowDeviceAccountAttempt() { return true; }",
					"@/lib/auth/activity": "export async function recordAuthActivity() {}",
					"@/lib/auth/mfa": "export async function verifySecondFactor() { return false; }",
				};
				builder.onResolve({ filter: /^(next\/server|@\/lib\/cloudflare|@\/lib\/auth\/cookies|@\/lib\/auth\/rate-limit|@\/lib\/auth\/activity|@\/lib\/auth\/mfa)$/ }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({ contents: stubs[args.path], loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const m = await import(pathToFileURL(join(outDir, "entry.mjs")).href);

const PASSWORD = "correct horse battery";
const FUTURE = "2099-01-01T10:00:00.000Z";
const FUTURE_2 = "2099-02-02T12:30:00.000Z";
const PAST = "2001-01-01T10:00:00.000Z";

async function createFixture(t) {
	m.clearApiKeyVerificationCache();
	const database = new m.SqliteDatabase(":memory:");
	const state = { database, queue: [], webUser: null };
	state.env = { DB: database, OUTBOUND_QUEUE: { send: async (message, options) => { state.queue.push({ message, options }); } } };
	globalThis.nativeB3aState = state;
	t.after(() => {
		database.db.close();
		m.clearApiKeyVerificationCache();
		delete globalThis.nativeB3aState;
	});
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	const hash = m.hashPassword(PASSWORD);
	const insertUser = database.db.prepare("INSERT INTO users (id, email, name, password_hash, role, created_at) VALUES (?, ?, ?, ?, 'user', 1)");
	insertUser.run("owner", "owner@one.test", "Owner", hash);
	insertUser.run("other", "other@one.test", "Other", hash);
	database.db.prepare("INSERT INTO domains (id, user_id, hostname, zone_id, status, created_at) VALUES ('d1', 'other', 'one.test', 'manual', 'active', 1)").run();
	const insertMailbox = database.db.prepare("INSERT INTO mailboxes (id, user_id, domain_id, local_part, type, created_at) VALUES (?, ?, 'd1', ?, ?, 1)");
	insertMailbox.run("m-own", "owner", "owner", "personal");
	insertMailbox.run("m-own2", "owner", "owner2", "personal");
	insertMailbox.run("m-other", "other", "other", "personal");
	insertMailbox.run("m-ro", "other", "ro", "shared");
	insertMailbox.run("m-obo", "other", "obo", "shared");
	const grant = database.db.prepare("INSERT INTO mailbox_access (id, mailbox_id, user_id, permission, created_at) VALUES (?, ?, 'owner', ?, 1)");
	grant.run("g1", "m-ro", "read_only");
	grant.run("g2", "m-obo", "send_on_behalf");

	const insertMessage = database.db.prepare(`INSERT INTO messages (id, user_id, mailbox_id, direction, from_addr, to_addr, status, read, thread_id, snippet, created_at)
		VALUES (?, ?, ?, ?, 'friend@example.com', 'owner@one.test', ?, 0, ?, 'preview', ?)`);
	let time = 1;
	const inbound = (id, mailbox, user = "owner") => insertMessage.run(id, user, mailbox, "inbound", "received", id, time++);
	inbound("in-own", "m-own");
	inbound("in-own2", "m-own2");
	inbound("in-other", "m-other", "other");
	inbound("in-ro", "m-ro", "other");
	const insertJob = database.db.prepare("INSERT INTO outbound_jobs (id, user_id, message_id, status, payload, scheduled_at, created_at, updated_at) VALUES (?, ?, ?, 'queued', '{}', 2000000000, 0, 0)");
	const scheduled = (id, mailbox, user = "owner") => {
		insertMessage.run(id, user, mailbox, "outbound", "queued", id, time++);
		insertJob.run(`job-${id}`, user, id);
	};
	scheduled("s-own", "m-own");
	scheduled("s-own2", "m-own2");
	scheduled("s-other", "m-other", "other");
	scheduled("s-ro", "m-ro", "other");
	scheduled("s-obo", "m-obo", "other");
	return { database, state };
}

const bearer = (key) => (key ? { Authorization: `Bearer ${key}` } : {});
const request = (method, path, { key, body } = {}) =>
	new Request(`https://mail.example${path}`, {
		method,
		headers: { "Content-Type": "application/json", ...bearer(key) },
		body: body === undefined ? undefined : JSON.stringify(body),
	});
const ctx = (messageId) => ({ params: Promise.resolve({ messageId }) });
const send = async (route, method, path, options, messageId) => {
	const response = await route(request(method, path, options), messageId ? ctx(messageId) : undefined);
	return { status: response.status, body: await response.json() };
};

async function deviceKey(email, scopes, database, mailboxIds) {
	const response = await m.deviceLogin(
		new Request("https://mail.example/api/auth/device", {
			method: "POST",
			headers: { "Content-Type": "application/json" },
			body: JSON.stringify({ email, password: PASSWORD, deviceName: "Test phone", ...(scopes ? { scopes } : {}) }),
		}),
	);
	assert.equal(response.status, 200);
	const { key, keyId } = await response.json();
	if (mailboxIds) {
		database.db.prepare("UPDATE api_keys SET mailbox_scope_enabled = 1 WHERE id = ?").run(keyId);
		for (const id of mailboxIds) database.db.prepare("INSERT INTO mcp_key_mailboxes (key_id, mailbox_id) VALUES (?, ?)").run(keyId, id);
	}
	return key;
}

const owner = { id: "owner", email: "owner@one.test", name: "Owner", role: "user", timeZone: null };
const snoozedUntil = (database, id) => database.db.prepare("SELECT snoozed_until AS v FROM messages WHERE id = ?").get(id).v;
const jobTime = (database, id) => database.db.prepare("SELECT scheduled_at AS v FROM outbound_jobs WHERE message_id = ?").get(id)?.v;
const messageStatus = (database, id) => database.db.prepare("SELECT status AS v FROM messages WHERE id = ?").get(id).v;

const EXTRAS = ["mail:extras"];

test("snooze: web and v1 give the same status, body and stored time", async (t) => {
	const { database, state } = await createFixture(t);
	state.webUser = owner;
	const key = await deviceKey("owner@one.test", EXTRAS, database);
	const cases = [
		["POST", { snoozedUntil: FUTURE }, "in-own"],
		["POST", { snoozedUntil: PAST }, "in-own"],
		["POST", { snoozedUntil: "not a date" }, "in-own"],
		["POST", { snoozedUntil: FUTURE }, "in-other"],
		["POST", { snoozedUntil: FUTURE }, "in-ro"],
		["POST", { snoozedUntil: FUTURE }, "no-such-message"],
		["POST", { snoozedUntil: FUTURE }, "s-own"],
		["DELETE", undefined, "in-own"],
		["DELETE", undefined, "in-other"],
		["DELETE", undefined, "no-such-message"],
	];
	for (const [method, body, id] of cases) {
		const run = async (surface) => {
			database.db.prepare("UPDATE messages SET snoozed_until = NULL").run();
			const web = method === "POST" ? m.webSnoozePost : m.webSnoozeDelete;
			const v1 = method === "POST" ? m.v1SnoozePost : m.v1SnoozeDelete;
			const result = surface === "web"
				? await send(web, method, `/api/messages/${id}/snooze`, { body }, id)
				: await send(v1, method, `/api/v1/messages/${id}/snooze`, { key, body }, id);
			return { ...result, stored: snoozedUntil(database, "in-own") };
		};
		const webResult = await run("web");
		const v1Result = await run("v1");
		assert.deepEqual(v1Result, webResult, `${method} ${id} ${JSON.stringify(body)}`);
	}
	// The happy paths really did something, and the denied ones really were denied.
	assert.deepEqual(await send(m.v1SnoozePost, "POST", "/api/v1/messages/in-own/snooze", { key, body: { snoozedUntil: FUTURE } }, "in-own"), { status: 200, body: { ok: true } });
	assert.equal(snoozedUntil(database, "in-own"), new Date(FUTURE).getTime() / 1000);
	assert.equal((await send(m.v1SnoozePost, "POST", "/api/v1/messages/in-other/snooze", { key, body: { snoozedUntil: FUTURE } }, "in-other")).status, 404);
	assert.equal((await send(m.v1SnoozePost, "POST", "/api/v1/messages/in-ro/snooze", { key, body: { snoozedUntil: FUTURE } }, "in-ro")).status, 404);
	assert.equal(snoozedUntil(database, "in-other"), null);
	assert.deepEqual(await send(m.v1SnoozeDelete, "DELETE", "/api/v1/messages/in-own/snooze", { key }, "in-own"), { status: 200, body: { ok: true } });
	assert.equal(snoozedUntil(database, "in-own"), null);
	// A body that is not JSON is a 400, not a crash.
	const broken = await m.v1SnoozePost(new Request("https://mail.example/x", { method: "POST", headers: bearer(key), body: "{" }), ctx("in-own"));
	assert.equal(broken.status, 400);
});

test("reschedule: web and v1 give the same status, body, stored time and queue wake-up", async (t) => {
	const { database, state } = await createFixture(t);
	state.webUser = owner;
	const key = await deviceKey("owner@one.test", EXTRAS, database);
	const cases = [
		[{ scheduledAt: FUTURE_2 }, "s-own"],
		[{ scheduledAt: PAST }, "s-own"],
		[{}, "s-own"],
		[{ scheduledAt: FUTURE_2 }, "in-own"],
		[{ scheduledAt: FUTURE_2 }, "s-other"],
		[{ scheduledAt: FUTURE_2 }, "s-ro"],
		[{ scheduledAt: FUTURE_2 }, "no-such-message"],
	];
	for (const [body, id] of cases) {
		const run = async (surface) => {
			database.db.prepare("UPDATE outbound_jobs SET scheduled_at = 2000000000").run();
			state.queue.length = 0;
			const result = surface === "web"
				? await send(m.webReschedule, "POST", `/api/messages/${id}/reschedule`, { body }, id)
				: await send(m.v1Reschedule, "POST", `/api/v1/messages/${id}/reschedule`, { key, body }, id);
			return { ...result, stored: jobTime(database, "s-own"), queued: state.queue.map(({ message }) => message.kind + message.scheduledAt) };
		};
		const webResult = await run("web");
		const v1Result = await run("v1");
		assert.deepEqual(v1Result, webResult, `${id} ${JSON.stringify(body)}`);
	}
	state.queue.length = 0;
	const done = await send(m.v1Reschedule, "POST", "/api/v1/messages/s-own/reschedule", { key, body: { scheduledAt: FUTURE_2 } }, "s-own");
	assert.deepEqual(done, { status: 200, body: { ok: true, scheduledAt: FUTURE_2 } });
	assert.equal(jobTime(database, "s-own"), new Date(FUTURE_2).getTime() / 1000);
	assert.equal(state.queue.length, 1);
	// Read-only access to the mailbox may see the message but not move its send time.
	const readOnly = await send(m.v1Reschedule, "POST", "/api/v1/messages/s-ro/reschedule", { key, body: { scheduledAt: FUTURE_2 } }, "s-ro");
	assert.equal(readOnly.status, 403);
	assert.equal((await send(m.v1Reschedule, "POST", "/api/v1/messages/s-obo/reschedule", { key, body: { scheduledAt: FUTURE_2 } }, "s-obo")).status, 200);
});

test("cancel-schedule and send-now follow the web permission rules", async (t) => {
	const { database, state } = await createFixture(t);
	state.webUser = owner;
	const key = await deviceKey("owner@one.test", EXTRAS, database);
	const web = await send(m.webCancel, "POST", "/api/messages/s-ro/cancel-schedule", {}, "s-ro");
	const v1 = await send(m.v1Cancel, "POST", "/api/v1/messages/s-ro/cancel-schedule", { key }, "s-ro");
	assert.deepEqual(v1, web);
	assert.equal(v1.status, 403);
	assert.equal((await send(m.v1Cancel, "POST", "/api/v1/messages/s-other/cancel-schedule", { key }, "s-other")).status, 404);
	assert.equal((await send(m.v1Cancel, "POST", "/api/v1/messages/in-own/cancel-schedule", { key }, "in-own")).status, 409);

	assert.deepEqual(await send(m.v1Cancel, "POST", "/api/v1/messages/s-own/cancel-schedule", { key }, "s-own"), { status: 200, body: { ok: true } });
	assert.equal(messageStatus(database, "s-own"), "draft");
	assert.equal(jobTime(database, "s-own"), undefined);
	assert.equal((await send(m.v1Cancel, "POST", "/api/v1/messages/s-own/cancel-schedule", { key }, "s-own")).status, 409);

	assert.equal((await send(m.v1SendNow, "POST", "/api/v1/messages/s-ro/send-now", { key }, "s-ro")).status, 403);
	assert.equal((await send(m.v1SendNow, "POST", "/api/v1/messages/s-other/send-now", { key }, "s-other")).status, 404);
	assert.equal((await send(m.v1SendNow, "POST", "/api/v1/messages/no-such-message/send-now", { key }, "no-such-message")).status, 404);
	assert.equal((await send(m.v1SendNow, "POST", "/api/v1/messages/in-own/send-now", { key }, "in-own")).status, 409);
});

test("every route is a 401 without a key and a 403 for a key without mail:extras", async (t) => {
	const { database } = await createFixture(t);
	const plain = await deviceKey("owner@one.test", undefined, database);
	const routes = [
		[m.v1SnoozePost, "POST", "/api/v1/messages/in-own/snooze", { snoozedUntil: FUTURE }, "in-own"],
		[m.v1SnoozeDelete, "DELETE", "/api/v1/messages/in-own/snooze", undefined, "in-own"],
		[m.v1Reschedule, "POST", "/api/v1/messages/s-own/reschedule", { scheduledAt: FUTURE }, "s-own"],
		[m.v1Cancel, "POST", "/api/v1/messages/s-own/cancel-schedule", undefined, "s-own"],
		[m.v1SendNow, "POST", "/api/v1/messages/s-own/send-now", undefined, "s-own"],
		[m.v1Messages, "GET", "/api/v1/messages?view=snoozed", undefined],
		[m.v1Messages, "GET", "/api/v1/messages?view=scheduled", undefined],
		[m.v1Scheduled, "GET", "/api/v1/scheduled", undefined],
		[m.v1Counts, "GET", "/api/v1/messages/counts", undefined],
	];
	for (const [route, method, path, body, id] of routes) {
		assert.equal((await send(route, method, path, { body }, id)).status, 401, `${method} ${path} without key`);
		assert.equal((await send(route, method, path, { key: "ep_not-a-real-key", body }, id)).status, 401, `${method} ${path} wrong key`);
		const forbidden = await send(route, method, path, { key: plain, body }, id);
		assert.equal(forbidden.status, 403, `${method} ${path} without mail:extras`);
		assert.deepEqual(forbidden.body, { error: "Forbidden" });
	}
	assert.equal(database.db.prepare("SELECT count(*) AS n FROM messages WHERE snoozed_until IS NOT NULL").get().n, 0);
	assert.equal(jobTime(database, "s-own"), 2000000000);
});

test("a key restricted to one mailbox cannot touch another mailbox", async (t) => {
	const { database, state } = await createFixture(t);
	const key = await deviceKey("owner@one.test", EXTRAS, database, ["m-own"]);
	database.db.prepare("UPDATE messages SET snoozed_until = 4000000000 WHERE id = 'in-own2'").run();
	state.queue.length = 0;

	assert.equal((await send(m.v1SnoozePost, "POST", "/api/v1/messages/in-own2/snooze", { key, body: { snoozedUntil: FUTURE } }, "in-own2")).status, 404);
	assert.equal((await send(m.v1SnoozeDelete, "DELETE", "/api/v1/messages/in-own2/snooze", { key }, "in-own2")).status, 404);
	assert.equal(snoozedUntil(database, "in-own2"), 4000000000, "the other mailbox's snooze is untouched");
	assert.equal((await send(m.v1Reschedule, "POST", "/api/v1/messages/s-own2/reschedule", { key, body: { scheduledAt: FUTURE_2 } }, "s-own2")).status, 404);
	assert.equal((await send(m.v1Cancel, "POST", "/api/v1/messages/s-own2/cancel-schedule", { key }, "s-own2")).status, 404);
	assert.equal((await send(m.v1SendNow, "POST", "/api/v1/messages/s-own2/send-now", { key }, "s-own2")).status, 404);
	assert.equal(jobTime(database, "s-own2"), 2000000000);
	assert.equal(messageStatus(database, "s-own2"), "queued");
	assert.equal(state.queue.length, 0);

	// The allowed mailbox still works.
	assert.equal((await send(m.v1SnoozePost, "POST", "/api/v1/messages/in-own/snooze", { key, body: { snoozedUntil: FUTURE } }, "in-own")).status, 200);

	// Lists and counts are narrowed to the allowed mailbox, and naming another one is a 404.
	database.db.prepare("UPDATE messages SET snoozed_until = 4000000000 WHERE id = 'in-own'").run();
	const snoozed = await send(m.v1Messages, "GET", "/api/v1/messages?view=snoozed", { key });
	assert.deepEqual(snoozed.body.messages.map((row) => row.id), ["in-own"]);
	const scheduled = await send(m.v1Scheduled, "GET", "/api/v1/scheduled", { key });
	assert.deepEqual(scheduled.body.messages.map((row) => row.id), ["s-own"]);
	assert.equal((await send(m.v1Messages, "GET", "/api/v1/messages?view=snoozed&mailboxId=m-own2", { key })).status, 404);
	assert.equal((await send(m.v1Scheduled, "GET", "/api/v1/scheduled?mailboxId=m-ro", { key })).status, 404);
	const counts = await send(m.v1Counts, "GET", "/api/v1/messages/counts", { key });
	assert.equal(counts.body.counts.folders.snoozed.total, 1);
	assert.equal(counts.body.counts.folders.inbox.total, 0, "in-own2 is not counted");
	assert.equal(counts.body.counts.folders.scheduled.total, 1);
	assert.equal((await send(m.v1Counts, "GET", "/api/v1/messages/counts?mailboxId=m-own2", { key })).status, 404);

	// A key restricted to a mailbox that has no messages gets an empty list, never the account's rows.
	const emptyKey = await deviceKey("owner@one.test", EXTRAS, database, ["m-other"]);
	assert.deepEqual((await send(m.v1Messages, "GET", "/api/v1/messages?view=scheduled", { key: emptyKey })).body.messages, []);
	assert.equal((await send(m.v1Counts, "GET", "/api/v1/messages/counts", { key: emptyKey })).body.counts.folders.scheduled.total, 0);
});

test("lists and counts: v1 matches the web, scheduled rows carry scheduledAt", async (t) => {
	const { database, state } = await createFixture(t);
	state.webUser = owner;
	const key = await deviceKey("owner@one.test", EXTRAS, database);
	database.db.prepare("UPDATE messages SET snoozed_until = 4000000000 WHERE id IN ('in-own', 'in-ro')").run();

	const web = (path) => send(m.webMessages, "GET", path, {});
	const v1 = (path) => send(m.v1Messages, "GET", path, { key });
	assert.deepEqual(await v1("/api/v1/messages?view=snoozed"), await web("/api/messages?snoozed=true"));
	assert.deepEqual(await v1("/api/v1/messages?view=scheduled"), await web("/api/messages?direction=outbound&scheduled=true"));
	assert.deepEqual((await send(m.v1Scheduled, "GET", "/api/v1/scheduled", { key })), await web("/api/messages?direction=outbound&scheduled=true"));
	assert.deepEqual(await v1("/api/v1/messages?view=scheduled&limit=2&offset=1"), await web("/api/messages?scheduled=true&limit=2&offset=1"));
	assert.deepEqual(await send(m.v1Counts, "GET", "/api/v1/messages/counts", { key }), await send(m.webCounts, "GET", "/api/messages/counts", {}));
	assert.deepEqual(await send(m.v1Counts, "GET", "/api/v1/messages/counts?mailboxId=m-ro", { key }), await send(m.webCounts, "GET", "/api/messages/counts?mailboxId=m-ro", {}));

	const snoozed = await v1("/api/v1/messages?view=snoozed");
	assert.deepEqual(snoozed.body.messages.map((row) => row.id).sort(), ["in-own", "in-ro"]);
	const scheduled = await v1("/api/v1/messages?view=scheduled");
	assert.deepEqual(scheduled.body.messages.map((row) => row.id).sort(), ["s-obo", "s-own", "s-own2", "s-ro"]);
	assert.equal(scheduled.body.total, 4);
	assert.ok(scheduled.body.messages.every((row) => row.scheduledAt === "2033-05-18T03:33:20.000Z"));
	assert.equal((await v1("/api/v1/messages?view=inbox")).status, 400);
	assert.equal((await send(m.v1Counts, "GET", "/api/v1/messages/counts?mailboxId=m-other", { key })).status, 404);
});

test("GET /api/v1/messages without a view still needs the legacy read scope", async (t) => {
	const { database } = await createFixture(t);
	const extras = await deviceKey("owner@one.test", EXTRAS, database);
	assert.equal((await send(m.v1Messages, "GET", "/api/v1/messages", { key: extras })).status, 401);
	database.db.prepare("UPDATE api_keys SET scopes = '[\"read\"]'").run();
	m.clearApiKeyVerificationCache();
	const legacy = await send(m.v1Messages, "GET", "/api/v1/messages", { key: extras });
	assert.equal(legacy.status, 200);
	assert.ok(legacy.body.messages.length > 0);
});

const sendBody = (overrides = {}) => ({ from: "owner@one.test", to: "friend@example.com", subject: "Hello", text: "Hi", mailboxId: "m-own", ...overrides });
const post = (key, body) => send(m.v1Send, "POST", "/api/v1/send", { key, body });
const messageCount = (database) => database.db.prepare("SELECT count(*) AS n FROM messages").get().n;

test("scheduled send: a native key may schedule, not send at once", async (t) => {
	const { database, state } = await createFixture(t);
	const key = await deviceKey("owner@one.test", EXTRAS, database);
	const before = messageCount(database);

	const done = await post(key, sendBody({ scheduledAt: FUTURE }));
	assert.equal(done.status, 200);
	assert.equal(done.body.scheduled, true);
	assert.equal(done.body.scheduledAt, FUTURE);
	assert.equal(jobTime(database, done.body.messageId), new Date(FUTURE).getTime() / 1000);
	assert.equal(messageStatus(database, done.body.messageId), "queued");
	assert.equal(state.queue.length, 1);
	assert.equal(state.queue[0].message.messageId, done.body.messageId);

	const after = messageCount(database);
	assert.equal(after, before + 1);
	const immediate = await post(key, sendBody());
	assert.equal(immediate.status, 403);
	assert.deepEqual(immediate.body, { error: "Forbidden" });
	// The 60 s clock-skew allowance of the web route would send this at once.
	const justNow = await post(key, sendBody({ scheduledAt: new Date(Date.now() - 30_000).toISOString() }));
	assert.equal(justNow.status, 400);
	assert.equal(messageCount(database), after, "nothing was stored or sent");
});

test("scheduled send rejects a past date for every key kind", async (t) => {
	const { database, state } = await createFixture(t);
	const native = await deviceKey("owner@one.test", EXTRAS, database);
	const before = messageCount(database);
	const response = await post(native, sendBody({ scheduledAt: PAST }));
	assert.equal(response.status, 400);
	assert.deepEqual(response.body, { error: "Scheduled time has already passed" });
	database.db.prepare("UPDATE api_keys SET scopes = '[\"send\"]'").run();
	m.clearApiKeyVerificationCache();
	assert.equal((await post(native, sendBody({ scheduledAt: PAST }))).status, 400, "same for a send key");
	assert.equal((await post(native, sendBody({ scheduledAt: "tomorrow" }))).status, 400);
	assert.equal(messageCount(database), before);
	assert.equal(state.queue.length, 0);
});

test("scheduled send keeps working for existing send keys and needs a scope", async (t) => {
	const { database, state } = await createFixture(t);
	const key = await deviceKey("owner@one.test", undefined, database);
	assert.equal((await post(key, sendBody({ scheduledAt: FUTURE }))).status, 401, "a jmap-only key may not schedule");
	assert.equal((await post(undefined, sendBody({ scheduledAt: FUTURE }))).status, 401);
	database.db.prepare("UPDATE api_keys SET scopes = '[\"send\"]'").run();
	m.clearApiKeyVerificationCache();
	const done = await post(key, sendBody({ scheduledAt: FUTURE }));
	assert.equal(done.status, 200);
	assert.equal(done.body.scheduled, true);
	assert.equal(state.queue.length, 1);
	assert.equal((await post(key, sendBody({ scheduledAt: "bad" }))).status, 400);
});

test("scheduled send respects the mailbox restriction and send_as / send_on_behalf", async (t) => {
	const { database, state } = await createFixture(t);
	const key = await deviceKey("owner@one.test", EXTRAS, database);
	const before = messageCount(database);

	// Read-only access to a shared mailbox cannot send, scheduled or not.
	const readOnly = await post(key, sendBody({ from: "ro@one.test", mailboxId: "m-ro", scheduledAt: FUTURE }));
	assert.equal(readOnly.status, 403);
	assert.equal((await post(key, sendBody({ from: "other@one.test", mailboxId: "m-other", scheduledAt: FUTURE }))).status, 403);
	// An address that does not belong to the chosen mailbox is refused.
	assert.equal((await post(key, sendBody({ from: "owner2@one.test", scheduledAt: FUTURE }))).status, 403);
	assert.equal(messageCount(database), before);
	assert.equal(state.queue.length, 0);

	// send_on_behalf goes out "on behalf of" the mailbox, exactly as on the web.
	const behalf = await post(key, sendBody({ from: "obo@one.test", mailboxId: "m-obo", scheduledAt: FUTURE }));
	assert.equal(behalf.status, 200);
	const stored = database.db.prepare("SELECT from_addr AS v FROM messages WHERE id = ?").get(behalf.body.messageId).v;
	assert.match(stored, /Owner on behalf of/);
	assert.match(stored, /obo@one\.test/);

	// A key restricted to another mailbox cannot schedule from this one.
	const restricted = await deviceKey("owner@one.test", EXTRAS, database, ["m-own2"]);
	const blocked = await post(restricted, sendBody({ scheduledAt: FUTURE }));
	assert.equal(blocked.status, 404);
	assert.deepEqual(blocked.body, { error: "Mailbox not found" });
	assert.equal((await post(restricted, sendBody({ mailboxId: "m-own2", from: "owner2@one.test", scheduledAt: FUTURE }))).status, 200);
});
