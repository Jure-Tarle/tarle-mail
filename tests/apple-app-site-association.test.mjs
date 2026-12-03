import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-aasa-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

await build({
	entryPoints: { route: join(root, "src/app/.well-known/apple-app-site-association/route.ts") },
	outdir: outDir,
	outExtension: { ".js": ".mjs" },
	bundle: true,
	platform: "node",
	format: "esm",
	target: "node22",
	tsconfig: join(root, "tsconfig.json"),
	logLevel: "silent",
});

const route = await import(pathToFileURL(join(outDir, "route.mjs")).href);

test("the association file names the native apps for password AutoFill", async () => {
	const response = await route.GET();
	assert.equal(response.status, 200);
	assert.match(response.headers.get("content-type") ?? "", /^application\/json/);
	const body = await response.json();
	assert.deepEqual(body, {
		webcredentials: { apps: ["5X435322LC.com.tarle.mail.ios", "5X435322LC.com.tarle.mail.mac"] },
	});
});
