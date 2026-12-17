import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-mobile-scope-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// A key the owner limited to some mailboxes must not learn about the others: push previews go out for every
// mailbox of the user, so such a key cannot register for push, and mailbox pictures follow the restriction.
await build({
	stdin: {
		contents: `
			export * as push from "./src/app/api/mobile/push/route.ts";
			export * as avatar from "./src/app/api/mobile/avatar/route.ts";
			export { createDeviceKey } from "./src/lib/auth/device-keys.ts";
			export { clearApiKeyVerificationCache } from "./src/lib/api/find-api-key.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "mobile-scope-entry.ts",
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
					"@/lib/cloudflare": "export function getEnv() { return globalThis.mobileScopeEnv; }",
				};
				builder.onResolve({ filter: /^(next\/server|@\/lib\/cloudflare)$/ }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({ contents: stubs[args.path], loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const m = await import(pathToFileURL(join(outDir, "entry.mjs")).href);

async function fixture(t) {
	m.clearApiKeyVerificationCache();
	const database = new m.SqliteDatabase(":memory:");
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	database.db.exec(`
		INSERT INTO users (id, email, password_hash, name, role, is_primary_admin, created_at) VALUES ('owner', 'owner@one.test', 'hash', 'Owner', 'admin', 1, 1);
		INSERT INTO domains (id, user_id, hostname, zone_id, status, created_at) VALUES ('one', 'owner', 'one.test', 'zone-one', 'active', 1);
		INSERT INTO mailboxes (id, user_id, domain_id, local_part, avatar_key, created_at) VALUES ('mb-a', 'owner', 'one', 'a', 'avatars/a', 1), ('mb-b', 'owner', 'one', 'b', 'avatars/b', 1);
	`);
	const BUCKET = { get: async (key) => ({ body: key, httpMetadata: { contentType: "image/png" } }) };
	const env = { DB: database, BUCKET };
	globalThis.mobileScopeEnv = env;
	t.after(() => { database.db.close(); delete globalThis.mobileScopeEnv; m.clearApiKeyVerificationCache(); });
	return {
		async key(mailboxIds) {
			const { id, key } = await m.createDeviceKey(env, "owner", "Phone", ["jmap"]);
			if (mailboxIds) {
				database.db.prepare("UPDATE api_keys SET mailbox_scope_enabled = 1 WHERE id = ?").run(id);
				for (const mailboxId of mailboxIds) database.db.prepare("INSERT INTO mcp_key_mailboxes (key_id, mailbox_id) VALUES (?, ?)").run(id, mailboxId);
			}
			return key;
		},
	};
}

const registration = { platform: "apns", token: "a".repeat(64), environment: "production", topic: "de.tarle.mail" };
const put = (key) => m.push.PUT(new Request("https://mail.example/api/mobile/push", { method: "PUT", headers: { authorization: `Bearer ${key}`, "content-type": "application/json" }, body: JSON.stringify(registration) }));

test("a key limited to some mailboxes cannot register for push, which previews mail of every mailbox", async (t) => {
	const f = await fixture(t);
	assert.equal((await put(await f.key(["mb-a"]))).status, 403);
	const full = await put(await f.key());
	assert.notEqual(full.status, 403, "a key for all mailboxes still registers");
	const everyMailboxTicked = await put(await f.key(["mb-a", "mb-b"]));
	assert.notEqual(everyMailboxTicked.status, 403, "an app password with every mailbox ticked still registers");
});

test("a limited key gets no picture for a mailbox outside its list", async (t) => {
	const f = await fixture(t);
	const key = await f.key(["mb-a"]);
	const picture = (mailbox) => m.avatar.GET(new Request(`https://mail.example/api/mobile/avatar?mailbox=${mailbox}`, { headers: { authorization: `Bearer ${key}` } }));
	assert.equal((await picture("mb-a")).status, 200);
	assert.equal((await picture("mb-b")).status, 404);
});
