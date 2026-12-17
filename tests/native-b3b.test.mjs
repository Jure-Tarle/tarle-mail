import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-native-b3b-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The native routes and the web routes they mirror run for real against an in-memory SQLite database.
// Only the environment lookup, the web session, the origin check and the device login's rate limit,
// activity log and second-factor check are stubbed.
await build({
	stdin: {
		contents: `
			export { POST as deviceLogin } from "./src/app/api/auth/device/route.ts";
			export { GET as webTemplatesGet, POST as webTemplatesPost } from "./src/app/api/templates/route.ts";
			export { DELETE as webTemplateDelete } from "./src/app/api/templates/[id]/route.ts";
			export { GET as webFollowUpsGet } from "./src/app/api/follow-ups/route.ts";
			export { PATCH as webFollowUpPatch } from "./src/app/api/follow-ups/[id]/route.ts";
			export { PUT as webMessageFollowUpPut } from "./src/app/api/messages/[messageId]/follow-up/route.ts";
			export { GET as webNotesGet, POST as webNotesPost } from "./src/app/api/messages/[messageId]/notes/route.ts";
			export { GET as webOpens } from "./src/app/api/messages/[messageId]/opens/route.ts";
			export { GET as webAuthentication } from "./src/app/api/messages/[messageId]/authentication/route.ts";
			export { POST as webSaveToDrive } from "./src/app/api/messages/[messageId]/attachments/[attachmentId]/save-to-drive/route.ts";
			export { GET as templatesGet, POST as templatesPost } from "./src/app/api/v1/templates/route.ts";
			export { PATCH as templatePatch, DELETE as templateDelete } from "./src/app/api/v1/templates/[id]/route.ts";
			export { GET as followUpsGet, POST as followUpsPost } from "./src/app/api/v1/follow-ups/route.ts";
			export { PATCH as followUpPatch, DELETE as followUpDelete } from "./src/app/api/v1/follow-ups/[id]/route.ts";
			export { POST as messageFollowUpPost } from "./src/app/api/v1/messages/[messageId]/follow-up/route.ts";
			export { GET as notesGet, POST as notesPost } from "./src/app/api/v1/messages/[messageId]/notes/route.ts";
			export { PATCH as notePatch, DELETE as noteDelete } from "./src/app/api/v1/messages/[messageId]/notes/[noteId]/route.ts";
			export { POST as unsubscribePost } from "./src/app/api/v1/messages/[messageId]/unsubscribe/route.ts";
			export { GET as authenticationGet } from "./src/app/api/v1/messages/[messageId]/authentication/route.ts";
			export { GET as bimiLogoGet } from "./src/app/api/v1/messages/[messageId]/bimi-logo/route.ts";
			export { GET as opensGet } from "./src/app/api/v1/messages/[messageId]/opens/route.ts";
			export { POST as saveToDrivePost } from "./src/app/api/v1/messages/[messageId]/attachments/[attachmentId]/save-to-drive/route.ts";
			export { hashPassword } from "./src/lib/auth/password.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "native-b3b-entry.ts",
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
					"@/lib/cloudflare": "export function getEnv() { return globalThis.nativeB3bEnv; }",
					"@/lib/auth/rate-limit": "export async function allowDeviceLoginAttempt() { return true; } export async function allowDeviceAccountAttempt() { return true; }",
					"@/lib/auth/activity": "export async function recordAuthActivity() {}",
					"@/lib/auth/mfa": "export async function verifySecondFactor() { return true; }",
					"@/lib/auth/cookies": "export async function getCurrentUser() { return globalThis.nativeB3bSession ?? null; }",
					"@/lib/api/auth": `
						import { NextResponse } from "next/server";
						export async function requireSessionUser() {
							const user = globalThis.nativeB3bSession ?? null;
							return user ? { user, error: null } : { user: null, error: NextResponse.json({ error: "Unauthorized" }, { status: 401 }) };
						}
					`,
					"@/lib/auth/origin": "export function hasValidSessionMutationOrigin() { return true; }",
				};
				const filter = /^(next\/server|@\/lib\/cloudflare|@\/lib\/auth\/rate-limit|@\/lib\/auth\/activity|@\/lib\/auth\/mfa|@\/lib\/auth\/cookies|@\/lib\/api\/auth|@\/lib\/auth\/origin)$/;
				builder.onResolve({ filter }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({ contents: stubs[args.path], loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const routes = await import(pathToFileURL(join(outDir, "entry.mjs")).href);
const { deviceLogin, hashPassword, clearApiKeyVerificationCache, SqliteDatabase, applyMigrations } = routes;

const PASSWORD = "correct horse battery";
const NOW = 1_700_000_000;

async function createFixture(t) {
	clearApiKeyVerificationCache();
	const database = new SqliteDatabase(":memory:");
	t.after(() => {
		database.db.close();
		clearApiKeyVerificationCache();
		delete globalThis.nativeB3bEnv;
		delete globalThis.nativeB3bSession;
	});
	await applyMigrations(database, join(root, "drizzle/migrations"));
	const hash = hashPassword(PASSWORD);
	const insertUser = database.db.prepare("INSERT INTO users (id, email, name, password_hash, role, drive_enabled, is_primary_admin, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, 1)");
	insertUser.run("admin", "admin@one.test", "Admin", hash, "admin", 1, 1);
	insertUser.run("member", "member@one.test", "Member", hash, "user", 1, 0);
	database.db.prepare("INSERT INTO domains (id, user_id, hostname, zone_id, status, created_at) VALUES ('d1', 'admin', 'one.test', 'manual', 'active', 1)").run();
	const insertMailbox = database.db.prepare("INSERT INTO mailboxes (id, user_id, domain_id, local_part, type, created_at) VALUES (?, ?, 'd1', ?, ?, 1)");
	insertMailbox.run("m-main", "member", "member", "personal");
	insertMailbox.run("m-second", "member", "second", "personal");
	insertMailbox.run("m-other", "admin", "admin", "personal");
	const insertMessage = database.db.prepare("INSERT INTO messages (id, user_id, mailbox_id, direction, from_addr, to_addr, subject, status, thread_id, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)");
	insertMessage.run("in-main", "member", "m-main", "inbound", "news@list.test", "member@one.test", "Hello", "received", null, NOW);
	insertMessage.run("sent-main", "member", "m-main", "outbound", "member@one.test", "friend@x.test", "Sent", "sent", null, NOW);
	insertMessage.run("sent-second", "member", "m-second", "outbound", "second@one.test", "friend@x.test", "Sent 2", "sent", null, NOW);
	insertMessage.run("in-other", "admin", "m-other", "inbound", "someone@x.test", "admin@one.test", "Private", "received", null, NOW);
	insertMessage.run("sent-other", "admin", "m-other", "outbound", "admin@one.test", "friend@x.test", "Private sent", "sent", null, NOW);
	database.db.prepare("INSERT INTO message_attachments (id, message_id, filename, content_type, size, r2_key, created_at) VALUES ('att1', 'in-main', 'a.txt', 'text/plain', 5, 'att/a.txt', 1)").run();
	database.db.prepare("INSERT INTO message_attachments (id, message_id, filename, content_type, size, r2_key, created_at) VALUES ('att-other', 'in-other', 'b.txt', 'text/plain', 5, 'att/b.txt', 1)").run();
	const bucket = { get: async (key) => (key.startsWith("att/") ? { body: null } : null), put: async () => {}, delete: async () => {}, head: async () => null };
	globalThis.nativeB3bEnv = { DB: database, BUCKET: bucket };
	return { database };
}

const login = async (scopes) =>
	(await (await deviceLogin(new Request("https://mail.example/api/auth/device", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ email: "member@one.test", password: PASSWORD, deviceName: "Phone", ...(scopes ? { scopes } : {}) }) }))).json());

const sessionUser = (database, id = "member") => {
	const row = database.db.prepare("SELECT * FROM users WHERE id = ?").get(id);
	// The web routes read the user as the drizzle `users` row: camelCase keys, booleans and dates.
	return {
		id: row.id,
		email: row.email,
		name: row.name,
		role: row.role,
		isPrimaryAdmin: !!row.is_primary_admin,
		canManageUsers: !!row.can_manage_users,
		canManageDomains: !!row.can_manage_domains,
		driveEnabled: !!row.drive_enabled,
		disabled: !!row.disabled,
	};
};

const request = (path, key, init = {}) =>
	new Request(`https://mail.example${path}`, {
		...init,
		headers: { ...(init.body ? { "Content-Type": "application/json" } : {}), ...(key ? { Authorization: `Bearer ${key}` } : {}) },
		body: init.body === undefined ? undefined : JSON.stringify(init.body),
	});
const ctx = (params) => ({ params: Promise.resolve(params) });
const stripIds = (value) => JSON.parse(JSON.stringify(value, (name, item) => (name === "id" || name === "dueAt" ? undefined : item)));

// Every route once, with the handler and a request that passes validation.
const MESSAGE_ROUTES = (id, key) => [
	["follow-up", () => routes.messageFollowUpPost(request(`/api/v1/messages/${id}/follow-up`, key, { method: "POST", body: { days: 3 } }), ctx({ messageId: id }))],
	["notes GET", () => routes.notesGet(request(`/api/v1/messages/${id}/notes`, key), ctx({ messageId: id }))],
	["notes POST", () => routes.notesPost(request(`/api/v1/messages/${id}/notes`, key, { method: "POST", body: { html: "<p>x</p>" } }), ctx({ messageId: id }))],
	["unsubscribe", () => routes.unsubscribePost(request(`/api/v1/messages/${id}/unsubscribe`, key, { method: "POST", body: {} }), ctx({ messageId: id }))],
	["authentication", () => routes.authenticationGet(request(`/api/v1/messages/${id}/authentication`, key), ctx({ messageId: id }))],
	["bimi-logo", () => routes.bimiLogoGet(request(`/api/v1/messages/${id}/bimi-logo`, key), ctx({ messageId: id }))],
	["opens", () => routes.opensGet(request(`/api/v1/messages/${id}/opens`, key), ctx({ messageId: id }))],
	["save-to-drive", () => routes.saveToDrivePost(request(`/api/v1/messages/${id}/attachments/att1/save-to-drive`, key, { method: "POST" }), ctx({ messageId: id, attachmentId: "att1" }))],
];
const OTHER_ROUTES = (key) => [
	["templates GET", () => routes.templatesGet(request("/api/v1/templates", key))],
	["templates POST", () => routes.templatesPost(request("/api/v1/templates", key, { method: "POST", body: { mailboxId: "m-main", from: "member@one.test", title: "T", text: "body" } }))],
	["template PATCH", () => routes.templatePatch(request("/api/v1/templates/x", key, { method: "PATCH", body: { title: "T" } }), ctx({ id: "x" }))],
	["template DELETE", () => routes.templateDelete(request("/api/v1/templates/x", key, { method: "DELETE" }), ctx({ id: "x" }))],
	["follow-ups GET", () => routes.followUpsGet(request("/api/v1/follow-ups", key))],
	["follow-ups POST", () => routes.followUpsPost(request("/api/v1/follow-ups", key, { method: "POST", body: { messageId: "sent-main", days: 3 } }))],
	["follow-up PATCH", () => routes.followUpPatch(request("/api/v1/follow-ups/x", key, { method: "PATCH", body: { action: "dismiss" } }), ctx({ id: "x" }))],
	["follow-up DELETE", () => routes.followUpDelete(request("/api/v1/follow-ups/x", key, { method: "DELETE" }), ctx({ id: "x" }))],
	["note PATCH", () => routes.notePatch(request("/api/v1/messages/in-main/notes/n", key, { method: "PATCH", body: { html: "x" } }), ctx({ messageId: "in-main", noteId: "n" }))],
	["note DELETE", () => routes.noteDelete(request("/api/v1/messages/in-main/notes/n", key, { method: "DELETE" }), ctx({ messageId: "in-main", noteId: "n" }))],
];

test("401 without a valid key on every route", async (t) => {
	await createFixture(t);
	for (const key of [null, "ep_not-a-real-key"]) {
		for (const [name, call] of [...OTHER_ROUTES(key), ...MESSAGE_ROUTES("in-main", key)]) {
			const response = await call();
			assert.equal(response.status, 401, `${name} with ${key}`);
		}
	}
});

test("403 without mail:extras on every route, even with other scopes", async (t) => {
	await createFixture(t);
	const { key } = await login(["settings", "drive"]);
	for (const [name, call] of [...OTHER_ROUTES(key), ...MESSAGE_ROUTES("in-main", key)]) {
		const response = await call();
		assert.equal(response.status, 403, name);
	}
});

test("a message of another account's mailbox is a 404 on every message route", async (t) => {
	const { database } = await createFixture(t);
	const { key } = await login(["mail:extras", "drive"]);
	for (const id of ["in-other", "sent-other", "missing"]) {
		for (const [name, call] of MESSAGE_ROUTES(id, key)) {
			const response = await call();
			assert.equal(response.status, 404, `${name} ${id}`);
		}
	}
	const post = await routes.followUpsPost(request("/api/v1/follow-ups", key, { method: "POST", body: { messageId: "sent-other", days: 3 } }));
	assert.equal(post.status, 404);
	assert.equal(database.db.prepare("SELECT count(*) AS n FROM follow_ups").get().n, 0);
	assert.equal(database.db.prepare("SELECT count(*) AS n FROM conversation_notes").get().n, 0);
	assert.equal(database.db.prepare("SELECT count(*) AS n FROM drive_items").get().n, 0);
});

test("templates: create and list match the web routes", async (t) => {
	const { database } = await createFixture(t);
	const { key } = await login(["mail:extras"]);
	globalThis.nativeB3bSession = sessionUser(database);
	const body = { mailboxId: "m-main", from: "member@one.test", title: "  Greeting  ", html: "<p>Hi</p>", text: "Hi" };

	const web = await routes.webTemplatesPost(request("/api/templates", null, { method: "POST", body }));
	const native = await routes.templatesPost(request("/api/v1/templates", key, { method: "POST", body }));
	assert.equal(web.status, 201);
	assert.equal(native.status, 201);
	const [webBody, nativeBody] = [await web.json(), await native.json()];
	assert.deepEqual(stripIds(nativeBody), stripIds(webBody));
	assert.equal(nativeBody.template.subject, "Greeting");
	const stored = database.db.prepare("SELECT user_id, mailbox_id, from_addr, status, direction, subject, snippet, html_body, text_body FROM messages WHERE id IN (?, ?) ORDER BY created_at, rowid").all(webBody.template.id, nativeBody.template.id);
	assert.deepEqual(stored[0], stored[1]);
	assert.equal(stored[1].status, "template");

	const invalid = [{ title: "", text: "x" }, { title: "T" }, { title: "T", html: "  ", text: " " }];
	for (const input of invalid) {
		const [w, n] = [await routes.webTemplatesPost(request("/api/templates", null, { method: "POST", body: { mailboxId: "m-main", from: "member@one.test", ...input } })), await routes.templatesPost(request("/api/v1/templates", key, { method: "POST", body: { mailboxId: "m-main", from: "member@one.test", ...input } }))];
		assert.equal(n.status, 400);
		assert.deepEqual(await n.json(), await w.json());
	}
	const [wForeign, nForeign] = [await routes.webTemplatesPost(request("/api/templates", null, { method: "POST", body: { ...body, mailboxId: "m-other" } })), await routes.templatesPost(request("/api/v1/templates", key, { method: "POST", body: { ...body, mailboxId: "m-other" } }))];
	assert.equal(nForeign.status, 403);
	assert.deepEqual(await nForeign.json(), await wForeign.json());

	const [wList, nList] = [await (await routes.webTemplatesGet(request("/api/templates", null))).json(), await (await routes.templatesGet(request("/api/v1/templates", key))).json()];
	assert.equal(nList.templates.length, 2);
	assert.deepEqual(nList, wList);
});

test("templates: edit and delete, only the caller's own", async (t) => {
	const { database } = await createFixture(t);
	const { key } = await login(["mail:extras"]);
	const created = await (await routes.templatesPost(request("/api/v1/templates", key, { method: "POST", body: { mailboxId: "m-main", from: "member@one.test", title: "A", text: "one" } }))).json();
	const id = created.template.id;

	const patched = await routes.templatePatch(request(`/api/v1/templates/${id}`, key, { method: "PATCH", body: { title: "B", html: "<b>two</b>" } }), ctx({ id }));
	assert.equal(patched.status, 200);
	assert.deepEqual((await patched.json()).template, { id, subject: "B", htmlBody: "<b>two</b>", textBody: "one" });
	const empty = await routes.templatePatch(request(`/api/v1/templates/${id}`, key, { method: "PATCH", body: { title: " " } }), ctx({ id }));
	assert.equal(empty.status, 400);

	database.db.prepare("INSERT INTO messages (id, user_id, mailbox_id, direction, from_addr, to_addr, subject, status, created_at) VALUES ('tpl-other', 'admin', 'm-other', 'outbound', 'admin@one.test', '', 'Theirs', 'template', 1)").run();
	for (const call of [
		() => routes.templatePatch(request("/api/v1/templates/tpl-other", key, { method: "PATCH", body: { title: "Mine" } }), ctx({ id: "tpl-other" })),
		() => routes.templateDelete(request("/api/v1/templates/tpl-other", key, { method: "DELETE" }), ctx({ id: "tpl-other" })),
		() => routes.templateDelete(request("/api/v1/templates/in-main", key, { method: "DELETE" }), ctx({ id: "in-main" })),
	]) {
		assert.equal((await call()).status, 404);
	}
	assert.equal((await routes.templateDelete(request(`/api/v1/templates/${id}`, key, { method: "DELETE" }), ctx({ id }))).status, 200);
	assert.equal(database.db.prepare("SELECT count(*) AS n FROM messages WHERE id = ?").get(id).n, 0);
	assert.equal(database.db.prepare("SELECT count(*) AS n FROM messages WHERE id = 'tpl-other'").get().n, 1);
});

test("follow-ups: create, list, snooze and dismiss match the web routes", async (t) => {
	const { database } = await createFixture(t);
	const { key } = await login(["mail:extras"]);
	globalThis.nativeB3bSession = sessionUser(database);

	const web = await routes.webMessageFollowUpPut(request("/api/messages/sent-main/follow-up", null, { method: "PUT", body: { days: 3 } }), ctx({ messageId: "sent-main" }));
	const viaMessage = await routes.messageFollowUpPost(request("/api/v1/messages/sent-second/follow-up", key, { method: "POST", body: { days: 3 } }), ctx({ messageId: "sent-second" }));
	assert.equal(web.status, 200);
	assert.equal(viaMessage.status, 200);
	const [webBody, nativeBody] = [await web.json(), await viaMessage.json()];
	assert.deepEqual(stripIds(nativeBody), stripIds(webBody));
	assert.equal(nativeBody.followUp.status, "pending");
	assert.ok(Math.abs(new Date(nativeBody.followUp.dueAt) - new Date(webBody.followUp.dueAt)) < 5_000);

	// Same errors as the web route: a received message, a bad delay.
	const bad = await routes.messageFollowUpPost(request("/api/v1/messages/in-main/follow-up", key, { method: "POST", body: { days: 3 } }), ctx({ messageId: "in-main" }));
	const badWeb = await routes.webMessageFollowUpPut(request("/api/messages/in-main/follow-up", null, { method: "PUT", body: { days: 3 } }), ctx({ messageId: "in-main" }));
	assert.equal(bad.status, 400);
	assert.deepEqual(await bad.json(), await badWeb.json());
	const noDays = await routes.messageFollowUpPost(request("/api/v1/messages/sent-main/follow-up", key, { method: "POST", body: { days: 0 } }), ctx({ messageId: "sent-main" }));
	assert.equal(noDays.status, 400);

	// POST /follow-ups with a message id does the same and re-arms the existing reminder.
	const created = await routes.followUpsPost(request("/api/v1/follow-ups", key, { method: "POST", body: { messageId: "sent-main", days: 7 } }));
	assert.equal(created.status, 200);
	assert.equal((await created.json()).followUp.id, webBody.followUp.id);
	assert.equal((await routes.followUpsPost(request("/api/v1/follow-ups", key, { method: "POST", body: { days: 7 } }))).status, 400);

	database.db.prepare("UPDATE follow_ups SET status = 'due'").run();
	const [wList, nList] = [await (await routes.webFollowUpsGet(request("/api/follow-ups", null))).json(), await (await routes.followUpsGet(request("/api/v1/follow-ups", key))).json()];
	assert.equal(nList.followUps.length, 2);
	assert.deepEqual(nList, wList);
	const byMailbox = await (await routes.followUpsGet(request("/api/v1/follow-ups?mailboxId=m-second", key))).json();
	assert.deepEqual(byMailbox.followUps.map((followUp) => followUp.messageId), ["sent-second"]);
	assert.equal((await routes.followUpsGet(request("/api/v1/follow-ups?mailboxId=m-other", key))).status, 404);

	const snoozed = await routes.followUpPatch(request(`/api/v1/follow-ups/${webBody.followUp.id}`, key, { method: "PATCH", body: { action: "snooze", days: 1 } }), ctx({ id: webBody.followUp.id }));
	assert.equal(snoozed.status, 200);
	assert.equal(database.db.prepare("SELECT status FROM follow_ups WHERE id = ?").get(webBody.followUp.id).status, "pending");
	const unknown = await routes.followUpPatch(request(`/api/v1/follow-ups/${webBody.followUp.id}`, key, { method: "PATCH", body: { action: "nope" } }), ctx({ id: webBody.followUp.id }));
	assert.equal(unknown.status, 400);
	const dismissed = await routes.followUpDelete(request(`/api/v1/follow-ups/${nativeBody.followUp.id}`, key, { method: "DELETE" }), ctx({ id: nativeBody.followUp.id }));
	assert.equal(dismissed.status, 200);
	assert.equal(database.db.prepare("SELECT status FROM follow_ups WHERE id = ?").get(nativeBody.followUp.id).status, "dismissed");
	assert.equal((await routes.followUpDelete(request("/api/v1/follow-ups/missing", key, { method: "DELETE" }), ctx({ id: "missing" }))).status, 404);

	// Another account's reminder is not reachable.
	database.db.prepare("INSERT INTO follow_ups (id, message_id, user_id, due_at, status, created_at) VALUES ('fup-other', 'sent-other', 'admin', 1, 'due', 1)").run();
	assert.equal((await routes.followUpPatch(request("/api/v1/follow-ups/fup-other", key, { method: "PATCH", body: { action: "dismiss" } }), ctx({ id: "fup-other" }))).status, 404);
	assert.equal(database.db.prepare("SELECT status FROM follow_ups WHERE id = 'fup-other'").get().status, "due");
});

test("notes: add, list, edit and delete, listing matches the web route", async (t) => {
	const { database } = await createFixture(t);
	const { key } = await login(["mail:extras"]);
	globalThis.nativeB3bSession = sessionUser(database);

	const added = await routes.notesPost(request("/api/v1/messages/in-main/notes", key, { method: "POST", body: { html: " <p>call back</p> ", attachToMessage: true } }), ctx({ messageId: "in-main" }));
	assert.equal(added.status, 201);
	const { note } = await added.json();
	assert.equal(note.html, "<p>call back</p>");
	assert.equal((await routes.notesPost(request("/api/v1/messages/in-main/notes", key, { method: "POST", body: { html: "  " } }), ctx({ messageId: "in-main" }))).status, 400);

	const [wList, nList] = [await (await routes.webNotesGet(request("/api/messages/in-main/notes", null), ctx({ messageId: "in-main" }))).json(), await (await routes.notesGet(request("/api/v1/messages/in-main/notes", key), ctx({ messageId: "in-main" }))).json()];
	assert.equal(nList.notes.length, 1);
	assert.deepEqual(nList, wList);

	const edited = await routes.notePatch(request(`/api/v1/messages/in-main/notes/${note.id}`, key, { method: "PATCH", body: { html: "<p>done</p>" } }), ctx({ messageId: "in-main", noteId: note.id }));
	assert.equal(edited.status, 200);
	assert.equal((await edited.json()).note.html, "<p>done</p>");
	assert.equal((await routes.notePatch(request("/api/v1/messages/in-main/notes/missing", key, { method: "PATCH", body: { html: "x" } }), ctx({ messageId: "in-main", noteId: "missing" }))).status, 404);
	assert.equal((await routes.noteDelete(request(`/api/v1/messages/in-main/notes/${note.id}`, key, { method: "DELETE" }), ctx({ messageId: "in-main", noteId: note.id }))).status, 200);
	assert.equal(database.db.prepare("SELECT count(*) AS n FROM conversation_notes").get().n, 0);
});

test("sender details and opens match the web routes", async (t) => {
	const { database } = await createFixture(t);
	const { key } = await login(["mail:extras"]);
	globalThis.nativeB3bSession = sessionUser(database);

	const [wAuth, nAuth] = [await routes.webAuthentication(request("/api/messages/in-main/authentication", null), ctx({ messageId: "in-main" })), await routes.authenticationGet(request("/api/v1/messages/in-main/authentication", key), ctx({ messageId: "in-main" }))];
	assert.equal(nAuth.status, 200);
	assert.equal(nAuth.headers.get("Cache-Control"), "private, no-store");
	assert.deepEqual(await nAuth.json(), await wAuth.json());
	const sentAuth = await (await routes.authenticationGet(request("/api/v1/messages/sent-main/authentication", key), ctx({ messageId: "sent-main" }))).json();
	assert.deepEqual(sentAuth, { available: false, reason: "outbound" });

	const [wOpens, nOpens] = [await routes.webOpens(request("/api/messages/sent-main/opens", null), ctx({ messageId: "sent-main" })), await routes.opensGet(request("/api/v1/messages/sent-main/opens", key), ctx({ messageId: "sent-main" }))];
	assert.equal(nOpens.status, 200);
	assert.deepEqual(await nOpens.json(), await wOpens.json());
	assert.deepEqual(await (await routes.opensGet(request("/api/v1/messages/in-main/opens", key), ctx({ messageId: "in-main" }))).json(), { tracking: null });

	// A sent message has no logo; the route answers 404 like the web route.
	assert.equal((await routes.bimiLogoGet(request("/api/v1/messages/sent-main/bimi-logo", key), ctx({ messageId: "sent-main" }))).status, 404);
});

test("unsubscribe: a message without a List-Unsubscribe is a 404 and a spam message a 409, like the web route", async (t) => {
	const { database } = await createFixture(t);
	const { key } = await login(["mail:extras"]);
	const call = (id, body = {}) => routes.unsubscribePost(request(`/api/v1/messages/${id}/unsubscribe`, key, { method: "POST", body }), ctx({ messageId: id }));
	const none = await call("in-main");
	assert.equal(none.status, 404);
	assert.deepEqual(await none.json(), { error: "This message does not offer a way to unsubscribe" });

	const link = database.db.prepare("UPDATE messages SET text_body = ? WHERE id = 'in-main'");
	link.run("Stop these mails: https://list.test/unsubscribe?u=1");
	const found = await call("in-main");
	assert.equal(found.status, 200);
	assert.deepEqual(await found.json(), { ok: true, method: "link", url: "https://list.test/unsubscribe?u=1" });

	const preview = await call("in-main", { previewOnly: true });
	assert.deepEqual(await preview.json(), { ok: true, preview: { sender: "news@list.test", count: 1 } });

	database.db.prepare("UPDATE messages SET status = 'spam' WHERE id = 'in-main'").run();
	assert.equal((await call("in-main")).status, 409);
});

test("a key restricted to a mailbox reaches nothing outside it", async (t) => {
	const { database } = await createFixture(t);
	const { key, keyId } = await login(["mail:extras", "drive"]);
	database.db.prepare("UPDATE api_keys SET mailbox_scope_enabled = 1 WHERE id = ?").run(keyId);
	database.db.prepare("INSERT INTO mcp_key_mailboxes (key_id, mailbox_id) VALUES (?, 'm-second')").run(keyId);
	clearApiKeyVerificationCache();
	const unrestricted = (await login(["mail:extras", "drive"])).key;

	// Messages in m-main belong to the account but not to this key.
	for (const [name, call] of MESSAGE_ROUTES("in-main", key)) {
		assert.equal((await call()).status, 404, name);
	}
	assert.equal((await routes.followUpsPost(request("/api/v1/follow-ups", key, { method: "POST", body: { messageId: "sent-main", days: 3 } }))).status, 404);
	assert.equal((await routes.messageFollowUpPost(request("/api/v1/messages/sent-second/follow-up", key, { method: "POST", body: { days: 3 } }), ctx({ messageId: "sent-second" }))).status, 200);
	assert.equal((await routes.messageFollowUpPost(request("/api/v1/messages/sent-main/follow-up", unrestricted, { method: "POST", body: { days: 3 } }), ctx({ messageId: "sent-main" }))).status, 200);
	database.db.prepare("UPDATE follow_ups SET status = 'due'").run();
	const list = await (await routes.followUpsGet(request("/api/v1/follow-ups", key))).json();
	assert.deepEqual(list.followUps.map((followUp) => followUp.messageId), ["sent-second"]);
	assert.equal((await routes.followUpsGet(request("/api/v1/follow-ups?mailboxId=m-main", key))).status, 404);
	const mainFollowUp = database.db.prepare("SELECT id FROM follow_ups WHERE message_id = 'sent-main'").get().id;
	assert.equal((await routes.followUpPatch(request(`/api/v1/follow-ups/${mainFollowUp}`, key, { method: "PATCH", body: { action: "dismiss" } }), ctx({ id: mainFollowUp }))).status, 404);
	assert.equal((await routes.followUpDelete(request(`/api/v1/follow-ups/${mainFollowUp}`, key, { method: "DELETE" }), ctx({ id: mainFollowUp }))).status, 404);
	assert.equal(database.db.prepare("SELECT status FROM follow_ups WHERE id = ?").get(mainFollowUp).status, "due");

	// Templates: the restricted key lists and creates only in its mailbox.
	const mainTemplate = await (await routes.templatesPost(request("/api/v1/templates", unrestricted, { method: "POST", body: { mailboxId: "m-main", from: "member@one.test", title: "Main", text: "x" } }))).json();
	const denied = await routes.templatesPost(request("/api/v1/templates", key, { method: "POST", body: { mailboxId: "m-main", from: "member@one.test", title: "Nope", text: "x" } }));
	assert.equal(denied.status, 403);
	const own = await routes.templatesPost(request("/api/v1/templates", key, { method: "POST", body: { mailboxId: "m-second", from: "second@one.test", title: "Second", text: "x" } }));
	assert.equal(own.status, 201);
	assert.deepEqual((await (await routes.templatesGet(request("/api/v1/templates", key))).json()).templates.map((template) => template.subject), ["Second"]);
	assert.equal((await routes.templatesGet(request("/api/v1/templates", unrestricted)).then((response) => response.json())).templates.length, 2);
	const mainId = mainTemplate.template.id;
	assert.equal((await routes.templatePatch(request(`/api/v1/templates/${mainId}`, key, { method: "PATCH", body: { title: "X" } }), ctx({ id: mainId }))).status, 404);
	assert.equal((await routes.templateDelete(request(`/api/v1/templates/${mainId}`, key, { method: "DELETE" }), ctx({ id: mainId }))).status, 404);
	assert.equal(database.db.prepare("SELECT count(*) AS n FROM messages WHERE id = ?").get(mainId).n, 1);
});

test("save-to-drive needs the drive scope as well and respects driveEnabled", async (t) => {
	const { database } = await createFixture(t);
	const call = (key, id = "in-main", attachment = "att1") => routes.saveToDrivePost(request(`/api/v1/messages/${id}/attachments/${attachment}/save-to-drive`, key, { method: "POST" }), ctx({ messageId: id, attachmentId: attachment }));

	const noDrive = (await login(["mail:extras"])).key;
	const forbidden = await call(noDrive);
	assert.equal(forbidden.status, 403);
	assert.equal(database.db.prepare("SELECT count(*) AS n FROM drive_items").get().n, 0);
	const driveOnly = (await login(["drive"])).key;
	assert.equal((await call(driveOnly)).status, 403);

	const both = (await login(["mail:extras", "drive"])).key;
	const saved = await call(both);
	assert.equal(saved.status, 200);
	const { item } = await saved.json();
	assert.equal(item.name, "a.txt");
	assert.equal(database.db.prepare("SELECT r2_key, owner_id FROM drive_items WHERE id = ?").get(item.id).r2_key, "att/a.txt");
	const again = await (await call(both)).json();
	assert.equal(again.alreadySaved, true);
	assert.equal(again.item.id, item.id);
	assert.equal((await call(both, "in-main", "missing")).status, 404);
	assert.equal((await call(both, "in-other", "att-other")).status, 404);

	// Drive switched off for the account after the key was issued: the web check applies.
	database.db.prepare("UPDATE users SET drive_enabled = 0 WHERE id = 'member'").run();
	assert.equal((await call(both)).status, 403);
});
