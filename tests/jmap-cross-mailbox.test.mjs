import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";

import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");

/**
 * A JMAP key limited to one mailbox must not reach a folder of another mailbox by naming it inside its own
 * mailbox's id (`<own mailbox>~f~<foreign folder>`), neither by destroying it nor by moving mail into it.
 */
const outDir = mkdtempSync(join(root, "node_modules", "tarle-mail-jmap-cross-test-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

await build({
	stdin: {
		contents: `
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
			export { getDb } from "./src/db/index.ts";
			export { emailSet } from "./src/lib/jmap/emails.ts";
			export { mailboxSet } from "./src/lib/jmap/mailboxes.ts";
			export { assertCallLimits, validateRequest } from "./src/lib/jmap/processor.ts";
		`,
		resolveDir: root,
		sourcefile: "jmap-cross-test-entry.ts",
	},
	outfile: join(outDir, "entry.mjs"),
	bundle: true,
	platform: "node",
	format: "esm",
	target: "node24",
	tsconfig: join(root, "tsconfig.json"),
	packages: "external",
	alias: { "next/headers": "next/headers.js", "next/server": "next/server.js", "cloudflare:workers": "./server/runtime/cloudflare-workers.ts" },
	logLevel: "silent",
});

const { SqliteDatabase, applyMigrations, getDb, emailSet, mailboxSet, validateRequest, assertCallLimits } = await import(pathToFileURL(join(outDir, "entry.mjs")).href);

async function fixture(t) {
	const database = new SqliteDatabase(":memory:");
	await applyMigrations(database, join(root, "drizzle/migrations"));
	t.after(() => database.db.close());
	database.db.exec(`
		INSERT INTO users (id, email, password_hash, name, role, is_primary_admin, created_at) VALUES ('owner', 'owner@one.test', 'hash', 'Owner', 'admin', 1, 1);
		INSERT INTO domains (id, user_id, hostname, zone_id, status, created_at) VALUES ('one', 'owner', 'one.test', 'zone-one', 'active', 1);
		INSERT INTO mailboxes (id, user_id, domain_id, local_part, display_name, use_all_domains, type, disabled, created_at) VALUES
			('mbx_a', 'owner', 'one', 'a', 'A', 0, 'personal', 0, 1),
			('mbx_b', 'owner', 'one', 'b', 'B', 0, 'personal', 0, 1);
		INSERT INTO folders (id, user_id, mailbox_id, name, created_at) VALUES ('fld_b', 'owner', 'mbx_b', 'Private', 1), ('fld_a', 'owner', 'mbx_a', 'Mine', 1);
		INSERT INTO messages (id, user_id, mailbox_id, folder_id, direction, from_addr, to_addr, status, read, starred, created_at) VALUES
			('msg_b', 'owner', 'mbx_b', 'fld_b', 'inbound', 'x@one.test', 'b@one.test', 'received', 0, 0, 2),
			('msg_a', 'owner', 'mbx_a', NULL, 'inbound', 'x@one.test', 'a@one.test', 'received', 0, 0, 2);
	`);
	const env = { DB: database };
	const ctx = {
		env,
		db: getDb(env),
		// A key that the owner limited to mailbox A.
		auth: { userId: "owner", email: "owner@one.test", scopes: ["jmap"], mailboxIds: ["mbx_a"], user: { id: "owner", email: "owner@one.test", role: "admin" } },
		accountId: "owner",
		origin: "http://test",
		createdIds: {},
	};
	return { sql: database.db, ctx };
}

test("Mailbox/set destroy cannot trash a folder of another mailbox through the own mailbox id", async (t) => {
	const { sql, ctx } = await fixture(t);
	const result = await mailboxSet(ctx, { accountId: "owner", destroy: ["mbx_a~f~fld_b"], onDestroyRemoveEmails: true });
	assert.deepEqual(result.destroyed, []);
	assert.equal(sql.prepare("SELECT status FROM messages WHERE id = 'msg_b'").get().status, "received", "mail in mailbox B was trashed");
	assert.equal(sql.prepare("SELECT count(*) AS n FROM folders WHERE id = 'fld_b'").get().n, 1);
});

test("Mailbox/set destroy still trashes the mail of an own folder", async (t) => {
	const { sql, ctx } = await fixture(t);
	sql.exec("UPDATE messages SET folder_id = 'fld_a' WHERE id = 'msg_a'");
	const result = await mailboxSet(ctx, { accountId: "owner", destroy: ["mbx_a~f~fld_a"], onDestroyRemoveEmails: true });
	assert.deepEqual(result.destroyed, ["mbx_a~f~fld_a"]);
	assert.equal(sql.prepare("SELECT status FROM messages WHERE id = 'msg_a'").get().status, "trash");
});

test("Email/set cannot move a message into a folder of another mailbox", async (t) => {
	const { sql, ctx } = await fixture(t);
	const result = await emailSet(ctx, { accountId: "owner", update: { msg_a: { mailboxIds: { "mbx_a~f~fld_b": true } } } });
	assert.ok(result.notUpdated?.msg_a, "the move into a foreign folder was accepted");
	assert.equal(sql.prepare("SELECT folder_id FROM messages WHERE id = 'msg_a'").get().folder_id, null);
});

test("a request over the advertised set and get limits is refused before any write", async (t) => {
	const { sql, ctx } = await fixture(t);
	const destroy = Array.from({ length: 101 }, (_, i) => `msg_${i}`);
	assert.throws(() => validateRequest({ using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"], methodCalls: [["Email/set", { accountId: "owner", destroy }, "0"]] }), /Too many objects/);
	assert.throws(() => validateRequest({ using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"], methodCalls: [["Email/get", { accountId: "owner", ids: Array.from({ length: 201 }, (_, i) => `m${i}`) }, "0"]] }), /Too many ids/);
	assert.equal(sql.prepare("SELECT count(*) AS n FROM messages").get().n, 2);
	void ctx;
});

test("the limits hold after a back-reference expands into a long id list", async () => {
	const resolved = { accountId: "owner", destroy: Array.from({ length: 250 }, (_, i) => `m${i}`) };
	assert.throws(() => assertCallLimits("Email/set", resolved), /Too many objects/);
	assert.doesNotThrow(() => assertCallLimits("Email/set", { accountId: "owner", destroy: ["m1"] }));
});
