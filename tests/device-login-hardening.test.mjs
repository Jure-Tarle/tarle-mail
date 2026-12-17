import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-device-login-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The public app sign-in (/api/auth/device) is reachable without Cloudflare Access, so guessing must be
// bounded per account (not only per IP address) and a second-factor code gets one try per challenge.
await build({
	stdin: {
		contents: `
			export { POST } from "./src/app/api/auth/device/route.ts";
			export { hashPassword } from "./src/lib/auth/password.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "device-login-entry.ts",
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
					"@/lib/cloudflare": "export function getEnv() { return globalThis.deviceLoginEnv; }",
					"@/lib/auth/activity": "export async function recordAuthActivity() {}",
					"@/lib/auth/mfa": "export async function verifySecondFactor(env, user, code) { return code === '123456'; }",
				};
				builder.onResolve({ filter: /^(next\/server|@\/lib\/cloudflare|@\/lib\/auth\/activity|@\/lib\/auth\/mfa)$/ }, (args) => ({ path: args.path, namespace: "stub" }));
				builder.onLoad({ filter: /.*/, namespace: "stub" }, (args) => ({ contents: stubs[args.path], loader: "js" }));
			},
		},
	],
	logLevel: "silent",
});

const m = await import(pathToFileURL(join(outDir, "entry.mjs")).href);
const PASSWORD = "correct horse battery";
const HASH = m.hashPassword(PASSWORD);

/** Behaves like a Workers rate limit binding with 10 calls a minute per key. */
function limiter() {
	const counts = new Map();
	return { limit: async ({ key }) => { counts.set(key, (counts.get(key) ?? 0) + 1); return { success: counts.get(key) <= 10 }; } };
}

async function fixture(t, { mfa = false } = {}) {
	const database = new m.SqliteDatabase(":memory:");
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	database.db.prepare("INSERT INTO users (id, email, password_hash, name, role, is_primary_admin, created_at, require_second_factor, totp_enabled, totp_secret) VALUES ('owner', 'owner@one.test', ?, 'Owner', 'admin', 1, 1, ?, ?, ?)").run(HASH, mfa ? 1 : 0, mfa ? 1 : 0, mfa ? "secret" : null);
	globalThis.deviceLoginEnv = { DB: database, DEVICE_LOGIN_RATE_LIMIT: limiter() };
	t.after(() => { database.db.close(); delete globalThis.deviceLoginEnv; });
	return database.db;
}

let ip = 0;
const signIn = (body) => m.POST(new Request("https://mail.example/api/auth/device", { method: "POST", headers: { "content-type": "application/json", "cf-connecting-ip": `198.51.100.${(ip++ % 250) + 1}` }, body: JSON.stringify({ deviceName: "Phone", ...body }) }));

test("password guessing against one account is stopped even when every guess comes from another address", async (t) => {
	await fixture(t);
	const statuses = [];
	for (let i = 0; i < 12; i++) statuses.push((await signIn({ email: "owner@one.test", password: `guess-${i}` })).status);
	assert.deepEqual(statuses.slice(0, 10), Array(10).fill(401));
	assert.deepEqual(statuses.slice(10), [429, 429], "a botnet can guess the owner's password without limit");
	assert.equal((await signIn({ email: "owner@one.test", password: PASSWORD })).status, 429, "the right password also waits once the account is throttled");
});

test("the account budget does not depend on how the address is written", async (t) => {
	await fixture(t);
	for (let i = 0; i < 10; i++) await signIn({ email: "owner@one.test", password: "x" });
	assert.equal((await signIn({ email: "OWNER@one.test", password: "x" })).status, 429);
});

test("a wrong second-factor code ends the challenge, so codes cannot be guessed on one challenge", async (t) => {
	await fixture(t, { mfa: true });
	const first = await (await signIn({ email: "owner@one.test", password: PASSWORD })).json();
	assert.ok(first.challengeToken);
	assert.equal((await signIn({ challengeToken: first.challengeToken, code: "000000" })).status, 401);
	assert.equal((await signIn({ challengeToken: first.challengeToken, code: "123456" })).status, 401, "the challenge took a second guess");
	const second = await (await signIn({ email: "owner@one.test", password: PASSWORD })).json();
	const done = await signIn({ challengeToken: second.challengeToken, code: "123456" });
	assert.equal(done.status, 200, "the right code on a fresh challenge still signs in");
});

test("an account has at most three open second-factor challenges", async (t) => {
	const sql = await fixture(t, { mfa: true });
	const statuses = [];
	for (let i = 0; i < 5; i++) statuses.push((await signIn({ email: "owner@one.test", password: PASSWORD })).status);
	assert.deepEqual(statuses, [200, 200, 200, 429, 429]);
	assert.equal(sql.prepare("SELECT count(*) AS n FROM login_challenges").get().n, 3);
});
