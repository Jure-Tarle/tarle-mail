import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import { DatabaseSync } from "node:sqlite";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const directory = mkdtempSync(join(root, "node_modules", "tarle-mail-remote-content-test-"));
after(() => rmSync(directory, { recursive: true, force: true }));
await build({
	entryPoints: [join(root, "src/components/messages/use-remote-content-utils.ts")],
	outfile: join(directory, "entry.mjs"),
	bundle: true,
	platform: "node",
	format: "esm",
	target: "node24",
	tsconfig: join(root, "tsconfig.json"),
	packages: "external",
	logLevel: "silent",
});
const { isRemoteContentRisky, shouldAutoLoadRemote } = await import(pathToFileURL(join(directory, "entry.mjs")).href);

test("always-load mode loads remote content in ordinary mail", () => {
	const risky = isRemoteContentRisky({ status: "received", spamVerdict: "inbox" });
	assert.equal(risky, false);
	assert.equal(shouldAutoLoadRemote({ mode: "allow" }, risky), true);
	assert.equal(shouldAutoLoadRemote({ mode: "allow" }, isRemoteContentRisky({ status: "received", spamVerdict: null })), true);
});

test("spam and suspicious mail never load remote content on their own", () => {
	for (const message of [{ status: "spam" }, { status: "received", spamVerdict: "spam" }, { status: "received", spamVerdict: "suspicious" }]) {
		assert.equal(isRemoteContentRisky(message), true, JSON.stringify(message));
		assert.equal(shouldAutoLoadRemote({ mode: "allow" }, isRemoteContentRisky(message)), false);
		assert.equal(shouldAutoLoadRemote({ mode: "new_sender", senderAllowed: true }, isRemoteContentRisky(message)), false);
	}
});

test("the migration switches accounts on the old ask default to always load, and keeps other choices", () => {
	const db = new DatabaseSync(":memory:");
	db.exec("CREATE TABLE users (id text PRIMARY KEY, remote_content_mode text NOT NULL)");
	db.exec("INSERT INTO users VALUES ('a', 'ask'), ('b', 'new_sender'), ('c', 'allow')");
	db.exec(readFileSync(join(root, "drizzle/migrations/0095_remote_content_allow.sql"), "utf8"));
	assert.deepEqual(db.prepare("SELECT id, remote_content_mode AS mode FROM users ORDER BY id").all().map((row) => ({ ...row })), [
		{ id: "a", mode: "allow" },
		{ id: "b", mode: "new_sender" },
		{ id: "c", mode: "allow" },
	]);
});
