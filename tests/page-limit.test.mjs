import assert from "node:assert/strict";
import test from "node:test";
import { build } from "esbuild";

const { outputFiles } = await build({ entryPoints: [new URL("../src/lib/http/page-limit.ts", import.meta.url).pathname], bundle: true, format: "esm", platform: "node", write: false, logLevel: "silent" });
const { pageLimit, pageOffset } = await import(`data:text/javascript;base64,${Buffer.from(outputFiles[0].text).toString("base64")}`);

test("a list limit is a whole number from 1 to the maximum; -1 never means 'all rows'", () => {
	assert.equal(pageLimit(null, 50, 100), 50);
	assert.equal(pageLimit("-1", 50, 100), 50);
	assert.equal(pageLimit("0", 50, 100), 50);
	assert.equal(pageLimit("abc", 50, 100), 50);
	assert.equal(pageLimit("1e9", 50, 100), 100);
	assert.equal(pageLimit("12.7", 50, 100), 12);
	assert.equal(pageLimit("30", 50, 100), 30);
});

test("an offset is a whole number of at least 0", () => {
	assert.equal(pageOffset(null), 0);
	assert.equal(pageOffset("-5"), 0);
	assert.equal(pageOffset("abc"), 0);
	assert.equal(pageOffset("40"), 40);
});
