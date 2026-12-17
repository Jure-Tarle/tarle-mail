import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-unsub-sender-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// "Unsubscribe and move to Trash" sweeps the sender's past mail. It must match that exact address: a newsletter
// from "news@shop.test" must not take mail from "boss-news@shop.test" or "news@shop.test.evil" with it.
await build({
	stdin: {
		contents: `
			export { unsubscribeMessage } from "./src/lib/email/unsubscribe-action.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "unsub-sender-entry.ts",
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
				builder.onResolve({ filter: /^next\/server$/ }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, () => ({ contents: "export const NextResponse = { json: (data, init) => Response.json(data, init) };", loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const m = await import(pathToFileURL(join(outDir, "entry.mjs")).href);

test("the trash sweep counts only mail from the exact sender address", async (t) => {
	const database = new m.SqliteDatabase(":memory:");
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	t.after(() => database.db.close());
	database.db.exec(`
		INSERT INTO users (id, email, password_hash, name, role, is_primary_admin, created_at) VALUES ('owner', 'owner@one.test', 'hash', 'Owner', 'admin', 1, 1);
		INSERT INTO domains (id, user_id, hostname, zone_id, status, created_at) VALUES ('one', 'owner', 'one.test', 'zone-one', 'active', 1);
		INSERT INTO mailboxes (id, user_id, domain_id, local_part, created_at) VALUES ('mb', 'owner', 'one', 'me', 1);
	`);
	const insert = database.db.prepare("INSERT INTO messages (id, user_id, mailbox_id, direction, from_addr, to_addr, subject, status, created_at) VALUES (?, 'owner', 'mb', 'inbound', ?, 'me@one.test', 's', 'received', 1)");
	insert.run("m1", "Shop News <news@shop.test>");
	insert.run("m2", "news@shop.test");
	insert.run("m3", "NEWS@Shop.test");
	insert.run("x1", "Boss <boss-news@shop.test>");
	insert.run("x2", "Fake <news@shop.test.evil>");
	insert.run("x3", "\"news@shop.test\" <attacker@evil.test>");
	const response = await m.unsubscribeMessage({ DB: database }, { id: "owner", role: "admin" }, "m1", { action: "unsubscribe_and_trash", previewOnly: true });
	const body = await response.json();
	assert.equal(body.preview.sender, "news@shop.test");
	assert.equal(body.preview.count, 3, "other senders whose address merely contains this one are swept too");
});

test("addresses with LIKE wildcards in them still match exactly", async (t) => {
	const database = new m.SqliteDatabase(":memory:");
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	t.after(() => database.db.close());
	database.db.exec(`
		INSERT INTO users (id, email, password_hash, name, role, is_primary_admin, created_at) VALUES ('owner', 'owner@one.test', 'hash', 'Owner', 'admin', 1, 1);
		INSERT INTO domains (id, user_id, hostname, zone_id, status, created_at) VALUES ('one', 'owner', 'one.test', 'zone-one', 'active', 1);
		INSERT INTO mailboxes (id, user_id, domain_id, local_part, created_at) VALUES ('mb', 'owner', 'one', 'me', 1);
	`);
	const insert = database.db.prepare("INSERT INTO messages (id, user_id, mailbox_id, direction, from_addr, to_addr, subject, status, created_at) VALUES (?, 'owner', 'mb', 'inbound', ?, 'me@one.test', 's', 'received', 1)");
	insert.run("m1", "Shop <first_last@shop.test>");
	insert.run("m2", "Shop Again <First_Last@shop.test>");
	insert.run("x1", "Other <firstXlast@shop.test>");
	const response = await m.unsubscribeMessage({ DB: database }, { id: "owner", role: "admin" }, "m1", { action: "unsubscribe_and_trash", previewOnly: true });
	assert.equal((await response.json()).preview.count, 2);
});
