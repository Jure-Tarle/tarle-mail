import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-booking-limit-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

// The public booking form is anonymous and every booking mails a stranger from the host's address and fills the
// host's calendar, so a host takes at most MAX_BOOKINGS_PER_HOST_PER_DAY public bookings in 24 hours.
await build({
	stdin: {
		contents: `
			export { bookingDailyLimitReached, createBookedCalendarEvents, MAX_BOOKINGS_PER_HOST_PER_DAY } from "./src/lib/booking/create.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "booking-limit-entry.ts",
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

async function fixture(t) {
	const database = new m.SqliteDatabase(":memory:");
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	database.db.exec("INSERT INTO users (id, email, password_hash, name, role, is_primary_admin, created_at) VALUES ('host', 'host@one.test', 'hash', 'Host', 'admin', 1, 1), ('other', 'other@one.test', 'hash', 'Other', 'user', 0, 1)");
	t.after(() => database.db.close());
	return { env: { DB: database }, sql: database.db };
}

const event = { name: "Intro", location: "", color: "blue", timeZone: "UTC", hostIds: ["host"] };
const slot = (i) => [new Date(Date.UTC(2099, 0, 1, 0, i * 30)).toISOString(), new Date(Date.UTC(2099, 0, 1, 0, i * 30 + 30)).toISOString()];

test("a host takes the daily maximum of public bookings, then the page stops for 24 hours", async (t) => {
	const { env, sql } = await fixture(t);
	for (let i = 0; i < m.MAX_BOOKINGS_PER_HOST_PER_DAY - 1; i++) assert.ok(await m.createBookedCalendarEvents(env, event, "Guest", `g${i}@x.test`, ...slot(i)));
	assert.equal(await m.bookingDailyLimitReached(env, ["host"]), false);
	assert.ok(await m.createBookedCalendarEvents(env, event, "Guest", "last@x.test", ...slot(99)));
	assert.equal(await m.bookingDailyLimitReached(env, ["host"]), true, "an anonymous script can book without limit");
	assert.equal(await m.bookingDailyLimitReached(env, ["other"]), false, "another host is not affected");
	sql.exec("UPDATE calendar_events SET created_at = created_at - 90000");
	assert.equal(await m.bookingDailyLimitReached(env, ["host"]), false, "the limit lasts one day");
});

test("events the host created themselves do not count", async (t) => {
	const { env, sql } = await fixture(t);
	const now = Math.floor(Date.now() / 1000);
	const insert = sql.prepare("INSERT INTO calendar_events (id, user_id, title, description, starts_at, ends_at, created_at, updated_at) VALUES (?, 'host', 'Own', 'Planning', 1, 2, ?, ?)");
	for (let i = 0; i < 30; i++) insert.run(`own${i}`, now, now);
	assert.equal(await m.bookingDailyLimitReached(env, ["host"]), false);
});
