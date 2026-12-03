import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const directory = mkdtempSync(join(root, "node_modules", "tarle-mail-dark-surface-test-"));
after(() => rmSync(directory, { recursive: true, force: true }));
await build({
	stdin: { contents: `export { DARK_MAIL_CONTRAST } from "./src/components/messages/email-html-renderer.tsx";`, resolveDir: root, sourcefile: "dark-surface-entry.ts", loader: "ts" },
	outfile: join(directory, "entry.mjs"),
	bundle: true,
	platform: "node",
	format: "esm",
	target: "node24",
	jsx: "automatic",
	tsconfig: join(root, "tsconfig.json"),
	packages: "external",
	logLevel: "silent",
});
const { DARK_MAIL_CONTRAST } = await import(pathToFileURL(join(directory, "entry.mjs")).href);

// The CSS filter chain invert(1) hue-rotate(180deg) contrast(c) on a grey channel value.
const darkFilter = (channel) => Math.min(1, Math.max(0, (1 - channel - 0.5) * DARK_MAIL_CONTRAST + 0.5));

test("white mail paper becomes the dark reading-pane surface, not a black slab", () => {
	const css = readFileSync(join(root, "src/app/globals.css"), "utf8");
	const surface = css.match(/\.dark\s*{[^}]*--color-white:\s*#([0-9a-f]{6})/i)[1];
	const surfaceGrey = [0, 2, 4].map((i) => parseInt(surface.slice(i, i + 2), 16)).reduce((a, b) => a + b) / 3;
	assert.ok(Math.abs(darkFilter(1) * 255 - surfaceGrey) <= 3, `white maps to ${Math.round(darkFilter(1) * 255)}, surface is ${surfaceGrey}`);
});

test("dark mail text stays clearly readable on that surface", () => {
	const luminance = (v) => (v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
	const ratio = (a, b) => (Math.max(luminance(a), luminance(b)) + 0.05) / (Math.min(luminance(a), luminance(b)) + 0.05);
	// #333333, the body colour of the Apple support mail.
	assert.ok(ratio(darkFilter(0x33 / 255), darkFilter(1)) >= 4.5, "WCAG AA contrast for body text");
	assert.ok(ratio(darkFilter(0), darkFilter(1)) >= 7, "black text keeps AAA contrast");
});
