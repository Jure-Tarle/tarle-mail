import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import test, { after } from "node:test";
import { build } from "esbuild";
import { generateText } from "ai";

// The AI provider keys an administrator saves for the assistant must reach only the provider: not another host
// through a redirect, not the people who use the assistant through an error text, and not a backup in plain text
// through the old single-key column.
const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const directory = mkdtempSync(join(root, "tests", ".tmp-agent-key-safety-"));
after(() => rmSync(directory, { recursive: true, force: true }));

const common = { bundle: true, platform: "node", format: "esm", target: "node22", packages: "external", logLevel: "silent", tsconfig: join(root, "tsconfig.json") };

// The model with a provider configuration the test hands in.
await build({
	...common,
	entryPoints: [join(root, "src/lib/agent/model.ts")],
	outfile: join(directory, "model.mjs"),
	plugins: [{
		name: "provider-config",
		setup(builder) {
			builder.onLoad({ filter: /[\\/]agent[\\/]provider\.ts$/ }, () => ({
				contents: "export async function getAgentProviderConfig() { return globalThis.keySafetyProvider; }",
				loader: "ts",
			}));
		},
	}],
});
const { getAgentModel } = await import(pathToFileURL(join(directory, "model.mjs")).href);

// The real provider configuration and error texts against SQLite.
await build({
	...common,
	stdin: {
		contents: `
			export { getAgentProviderConfig } from "./src/lib/agent/provider.ts";
			export { agentProviderErrorMessage } from "./src/lib/agent/errors.ts";
			export { SqliteDatabase } from "./server/runtime/sqlite-database.ts";
			export { applyMigrations } from "./server/runtime/migrate.ts";
		`,
		resolveDir: root,
		sourcefile: "agent-key-safety-entry.ts",
	},
	outfile: join(directory, "entry.mjs"),
	alias: { "cloudflare:workers": "./server/runtime/cloudflare-workers.ts" },
});
const m = await import(pathToFileURL(join(directory, "entry.mjs")).href);

test("the provider key is not sent along a redirect", async t => {
	globalThis.keySafetyProvider = {
		provider: "compatible", preset: "anthropic", baseUrl: "https://api.anthropic.com/v1", apiKey: "sk-saved", apiKeys: [{ id: null, secret: "sk-saved" }],
		model: "claude-haiku-4-5", models: ["claude-haiku-4-5"], rates: {}, source: "saved",
	};
	t.after(() => { delete globalThis.keySafetyProvider; });
	const redirects = [];
	t.mock.method(globalThis, "fetch", async (_url, init) => {
		redirects.push(init?.redirect);
		return Response.json({ id: "msg_1", type: "message", role: "assistant", model: "claude-haiku-4-5", content: [{ type: "text", text: "OK" }], stop_reason: "end_turn", stop_sequence: null, usage: { input_tokens: 1, output_tokens: 1 } });
	});
	const { model } = await getAgentModel({});
	assert.equal((await generateText({ model, prompt: "Say OK" })).text, "OK");
	assert.deepEqual(redirects, ["manual"]);
});

for (const status of [401, 403]) {
	test(`a rejected key (${status}) shows a fixed text, not what the provider wrote`, () => {
		const error = { statusCode: status, responseBody: JSON.stringify({ error: { message: "Incorrect API key provided: sk-live-abcd1234 for org-secret" } }) };
		const message = m.agentProviderErrorMessage(error);
		assert.doesNotMatch(message, /sk-live|org-secret|Incorrect API key/);
		assert.match(message, /administrator/i);
	});
}

test("a rejected key reported in a stream error part shows the fixed text too", () => {
	const message = m.agentProviderErrorMessage({ code: 401, message: "No auth credentials found for sk-or-v1-abcd" });
	assert.doesNotMatch(message, /sk-or|credentials/);
});

test("other provider errors still say what went wrong", () => {
	const error = { statusCode: 400, responseBody: JSON.stringify({ error: { message: "max_tokens is too large" } }) };
	assert.equal(m.agentProviderErrorMessage(error), "AI provider error 400: max_tokens is too large");
});

test("a key in the old single-key column moves into the encrypted list, whichever provider is chosen", async t => {
	const database = new m.SqliteDatabase(":memory:");
	t.after(() => database.db.close());
	await m.applyMigrations(database, join(root, "drizzle/migrations"));
	database.db.prepare("INSERT INTO app_settings (id, updated_at) VALUES ('default', 0) ON CONFLICT (id) DO NOTHING").run();
	database.db.prepare("UPDATE app_settings SET agent_provider = 'cloudflare', agent_api_key = 'sk-legacy-secret' WHERE id = 'default'").run();
	const env = { DB: database, SECRETS_ENCRYPTION_KEY: randomBytes(32).toString("base64") };

	const config = await m.getAgentProviderConfig(env);

	assert.equal(config.provider, "cloudflare");
	assert.equal(database.db.prepare("SELECT agent_api_key FROM app_settings WHERE id = 'default'").get().agent_api_key, null);
	const rows = database.db.prepare("SELECT secret, hint FROM agent_api_keys").all();
	assert.equal(rows.length, 1);
	assert.match(rows[0].secret, /^v1:/);
	assert.equal(rows[0].hint, "cret");
});
