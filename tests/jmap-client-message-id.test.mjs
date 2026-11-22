import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-jmap-client-message-id-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// Email/set create, Email/query and EmailSubmission/set run for real against an in-memory SQLite
// database, with sendEmail going through a stubbed Cloudflare binding or a stubbed Resend fetch.
await build({
	stdin: {
		contents: `
			export { handleJmapRequest } from "./src/lib/jmap/handler.ts";
			export { identityId, encodeMailboxRef } from "./src/lib/jmap/ids.ts";
			export { readClientMessageId } from "./src/lib/jmap/email-import-utils.ts";
			export { parseClientMessageId } from "./src/lib/email/thread-lookup.ts";
			export { createDeviceKey } from "./src/lib/auth/device-keys.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "jmap-client-message-id-entry.ts",
	},
	outfile: join(outDir, "entry.mjs"),
	bundle: true,
	platform: "node",
	format: "esm",
	target: "node22",
	tsconfig: join(root, "tsconfig.json"),
	packages: "external",
	alias: { "cloudflare:workers": "./server/runtime/cloudflare-workers.ts" },
	logLevel: "silent",
});

const m = await import(pathToFileURL(join(outDir, "entry.mjs")).href);

const USING = ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail", "urn:ietf:params:jmap:submission"];
const DRAFTS = m.encodeMailboxRef({ kind: "role", mailboxId: "mbx", role: "drafts" });
const IDENTITY = m.identityId("mbx", "me@one.test");
const CLIENT_ID = "6f1c2a9e-7d1b-4f43-9d0e-aa11bb22cc33@client.example";

async function createFixture(t, provider = "cloudflare") {
	m.clearApiKeyVerificationCache();
	const database = new m.SqliteDatabase(":memory:");
	const sent = [];
	const env = {
		DB: database,
		RESEND_API_KEY: "re_test",
		EMAIL: { send: async (message) => { sent.push(message); return { messageId: "<provider-assigned@cf.example>" }; } },
	};
	t.after(() => {
		database.db.close();
		m.clearApiKeyVerificationCache();
	});
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	database.db.prepare("INSERT INTO users (id, email, name, password_hash, role, created_at) VALUES ('u1', 'me@one.test', 'Me', 'x', 'user', 1)").run();
	database.db.prepare("INSERT INTO domains (id, user_id, hostname, zone_id, status, sending_provider, created_at) VALUES ('d1', 'u1', 'one.test', 'manual', 'active', ?, 1)").run(provider);
	database.db.prepare("INSERT INTO mailboxes (id, user_id, domain_id, local_part, type, created_at) VALUES ('mbx', 'u1', 'd1', 'me', 'personal', 1)").run();
	const { key } = await m.createDeviceKey(env, "u1", "Test phone", ["jmap"]);
	const call = async (methodCalls) => {
		const response = await m.handleJmapRequest(
			new Request("https://mail.example/jmap/api", {
				method: "POST",
				headers: { "Content-Type": "application/json", Authorization: `Bearer ${key}` },
				body: JSON.stringify({ using: USING, methodCalls }),
			}),
			env,
		);
		assert.equal(response.status, 200);
		return (await response.json()).methodResponses;
	};
	return { database, env, sent, call };
}

const draft = (extra = {}) => ({
	mailboxIds: { [DRAFTS]: true },
	from: [{ email: "me@one.test" }],
	to: [{ email: "you@example.com" }],
	subject: "Hello",
	textBody: [{ partId: "1" }],
	bodyValues: { 1: { value: "Body" } },
	...extra,
});
const queryByHeader = (id) => ["Email/query", { filter: { header: ["Message-ID", id] } }, "q"];

test("a draft created with messageId is found by the Message-ID header query", async (t) => {
	const { call, database } = await createFixture(t);
	const [[, set]] = await call([["Email/set", { create: { d1: draft({ messageId: [CLIENT_ID] }) } }, "c"]]);
	assert.deepEqual(set.notCreated, {});
	assert.deepEqual(set.created.d1.messageId, [CLIENT_ID]);
	const stored = database.db.prepare("SELECT provider_message_id AS v FROM messages WHERE id = ?").get(set.created.d1.id).v;
	assert.equal(stored, `<${CLIENT_ID}>`);
	for (const form of [CLIENT_ID, `<${CLIENT_ID}>`]) {
		const [[, found]] = await call([queryByHeader(form)]);
		assert.deepEqual(found.ids, [set.created.d1.id]);
	}
	const [[, none]] = await call([queryByHeader("other@client.example")]);
	assert.deepEqual(none.ids, []);
});

test("the header:Message-ID spellings are accepted, and must agree with messageId", async (t) => {
	const { call } = await createFixture(t);
	const [[, set]] = await call([["Email/set", {
		create: {
			raw: draft({ "header:Message-ID": `<${CLIENT_ID}>` }),
			list: draft({ "header:message-id:asMessageIds": ["list@client.example"], messageId: ["list@client.example"] }),
			clash: draft({ "header:Message-ID": "a@client.example", messageId: ["b@client.example"] }),
		},
	}, "c"]]);
	assert.deepEqual(set.created.raw.messageId, [CLIENT_ID]);
	assert.deepEqual(set.created.list.messageId, ["list@client.example"]);
	assert.equal(set.notCreated.clash.type, "invalidProperties");
	assert.deepEqual(set.notCreated.clash.properties.sort(), ["header:Message-ID", "messageId"].sort());
});

test("an invalid Message-ID is invalidProperties and creates nothing", async (t) => {
	const { call, database } = await createFixture(t);
	const bad = [
		["messageId", [""]],
		["messageId", ["no-at-sign"]],
		["messageId", ["a b@client.example"]],
		["messageId", ["<a@client.example"]],
		["messageId", ["a@client.example\r\nBcc: x@example.com"]],
		["messageId", ["a@client.example", "b@client.example"]],
		["messageId", "a@client.example"],
		["messageId", [`${"a".repeat(250)}@client.example`]],
		["header:Message-ID", "<a@client.example> <b@client.example>"],
	];
	for (const [property, value] of bad) {
		const [[, set]] = await call([["Email/set", { create: { d: draft({ [property]: value }) } }, "c"]]);
		assert.equal(set.notCreated.d?.type, "invalidProperties", JSON.stringify([property, value]));
		assert.deepEqual(set.notCreated.d.properties, [property]);
	}
	assert.equal(database.db.prepare("SELECT count(*) AS n FROM messages").get().n, 0);
});

test("the same Message-ID on a second create is allowed and the query returns both", async (t) => {
	const { call } = await createFixture(t);
	const [[, set]] = await call([["Email/set", { create: { a: draft({ messageId: [CLIENT_ID] }), b: draft({ messageId: [CLIENT_ID] }) } }, "c"]]);
	const [[, found]] = await call([queryByHeader(CLIENT_ID)]);
	assert.deepEqual(found.ids.sort(), [set.created.a.id, set.created.b.id].sort());
});

test("submitting through Cloudflare keeps the client id on the sent copy and in References", async (t) => {
	const { call, database, sent } = await createFixture(t);
	const [[, set]] = await call([["Email/set", { create: { d1: draft({ messageId: [CLIENT_ID] }) } }, "c"]]);
	const [[name, submission]] = await call([["EmailSubmission/set", { create: { s1: { emailId: set.created.d1.id, identityId: IDENTITY } } }, "s"]]);
	assert.equal(name, "EmailSubmission/set");
	assert.deepEqual(submission.notCreated, {});
	const [[, found]] = await call([queryByHeader(CLIENT_ID)]);
	assert.deepEqual(found.ids, [submission.created.s1.id]);
	const row = database.db.prepare("SELECT status, provider_message_id AS id FROM messages WHERE id = ?").get(submission.created.s1.id);
	assert.deepEqual({ ...row }, { status: "sent", id: `<${CLIENT_ID}>` });
	// Cloudflare assigns its own Message-ID, so the header is not sent and replies thread through References.
	assert.equal(sent.length, 1);
	assert.equal(sent[0].headers?.["Message-ID"], undefined);
	assert.equal(sent[0].headers?.References, `<${CLIENT_ID}>`);
});

test("submitting through Resend puts the client id on the wire and on the sent copy", async (t) => {
	const { call, database } = await createFixture(t, "resend");
	const requests = [];
	const realFetch = globalThis.fetch;
	globalThis.fetch = async (url, init) => {
		requests.push({ url: String(url), body: JSON.parse(init.body) });
		return Response.json({ id: "resend-1" });
	};
	t.after(() => { globalThis.fetch = realFetch; });
	const [[, set]] = await call([["Email/set", { create: { d1: draft({ messageId: [CLIENT_ID] }) } }, "c"]]);
	const [[, submission]] = await call([["EmailSubmission/set", { create: { s1: { emailId: set.created.d1.id, identityId: IDENTITY } } }, "s"]]);
	assert.deepEqual(submission.notCreated, {});
	assert.equal(requests.length, 1);
	assert.equal(requests[0].body.headers["Message-ID"], `<${CLIENT_ID}>`);
	const row = database.db.prepare("SELECT provider_message_id AS id FROM messages WHERE id = ?").get(submission.created.s1.id);
	assert.equal(row.id, `<${CLIENT_ID}>`);
	const [[, found]] = await call([queryByHeader(CLIENT_ID)]);
	assert.deepEqual(found.ids, [submission.created.s1.id]);
});

test("a draft without a client Message-ID still sends with the provider's id", async (t) => {
	const { call, database, sent } = await createFixture(t);
	const [[, set]] = await call([["Email/set", { create: { d1: draft() } }, "c"]]);
	assert.equal(set.created.d1.messageId, null);
	const [[, submission]] = await call([["EmailSubmission/set", { create: { s1: { emailId: set.created.d1.id, identityId: IDENTITY } } }, "s"]]);
	const row = database.db.prepare("SELECT provider_message_id AS id FROM messages WHERE id = ?").get(submission.created.s1.id);
	assert.equal(row.id, "<provider-assigned@cf.example>");
	assert.equal(sent[0].headers?.References, undefined);
});

test("parseClientMessageId accepts RFC 5322 msg-ids only", () => {
	assert.equal(m.parseClientMessageId("<a.b@c.example>"), "a.b@c.example");
	assert.equal(m.parseClientMessageId(" a+b_c@[192.0.2.1] "), "a+b_c@[192.0.2.1]");
	assert.equal(m.parseClientMessageId(`${"a".repeat(240)}@c.example`), `${"a".repeat(240)}@c.example`);
	for (const value of [null, 5, "", "@c.example", "a@", "a..b@c.example", ".a@c.example", "a@c.example>", "<a@c.example", "a@@c.example", "a@c.example x", `${"a".repeat(256)}@c.example`]) {
		assert.equal(m.parseClientMessageId(value), null, String(value));
	}
});
