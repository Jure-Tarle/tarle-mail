import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import test, { after } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outDir = mkdtempSync(join(root, "tests", ".tmp-access-bypass-"));
after(() => rmSync(outDir, { recursive: true, force: true }));

await build({
	entryPoints: { bypass: join(root, "src/lib/security/access-bypass.ts") },
	outdir: outDir,
	outExtension: { ".js": ".mjs" },
	bundle: true,
	platform: "node",
	format: "esm",
	target: "node22",
	tsconfig: join(root, "tsconfig.json"),
	logLevel: "silent",
});

const { ACCESS_BYPASS_GROUPS, isAccessBypassPath } = await import(pathToFileURL(join(outDir, "bypass.mjs")).href);
const script = join(root, "scripts", "setup-access.mjs");
const { BYPASS_GROUPS, buildPlan, destinationsFor, parseArgs, planUpdates } = await import(pathToFileURL(script).href);

test("bypass matcher accepts the externally called paths", () => {
	for (const path of [
		"/api/inbound",
		"/api/inbound/resend",
		"/api/inbound/ses",
		"/book/user1",
		"/book/user1/event1",
		"/c/alice",
		"/c/alice/intro",
		"/api/public/booking",
		"/api/public/booking/event1",
		"/d/token",
		"/api/drive/public/token",
		"/api/shared-files/abc",
		"/api/i/abcdefghijklmnopqrst.gif",
		"/bimi/tarle.de.svg",
		"/api/calendar/feed",
		"/api/v1/send",
		"/api/calendar/events/e1",
		"/mcp",
		"/jmap/session",
		"/.well-known/jmap",
		"/.well-known/apple-app-site-association",
		"/api/mobile/push",
		"/api/auth/device",
		"/_next/static/chunks/a.js",
		"/locales/de.json",
		"/manifest.webmanifest",
		"/sw.js",
		"/icon-192.png",
		"/api/branding/icon",
	]) {
		assert.equal(isAccessBypassPath(path), true, path);
	}
});

test("bypass matcher does not confuse prefixes or open the app", () => {
	for (const path of [
		"/",
		"/inbox",
		"/setup",
		"/login",
		"/bookx",
		"/book-admin",
		"/booking",
		"/cx",
		"/calendar",
		"/dx/token",
		"/drive",
		"/mcpx",
		"/jmapx",
		"/api/inboundx",
		"/api/inbound-admin",
		"/api/ix",
		"/bimix/tarle.de.svg",
		"/api/internal",
		"/api/messages",
		"/api/admin/general",
		"/api/auth/login",
		"/api/auth/device/extra-not-exact",
		"/api/calendar",
		"/api/calendar/feedx",
		"/api/calendar/feed/x",
		"/api/branding",
		"/api/branding/icon/x",
		"/api/remote-images",
		"/api/seed",
		"/sw.js/x",
		"/sw.jsx",
		"/_next/image",
		"/_next/staticx/a.js",
		"/.well-known/jmapx",
		"/.well-known/other",
		"/api/v10",
		"/api/booking",
		"/api/drive/items",
		"/api/shared-filesx",
	]) {
		assert.equal(isAccessBypassPath(path), false, path);
	}
});

test("bypass matcher accepts every group of native app routes under /api/v1 and /api/mobile", () => {
	for (const path of [
		// assistant (B18)
		"/api/v1/agent/chat",
		"/api/v1/agent/approvals/apr1/confirm",
		"/api/v1/agent/transcribe",
		"/api/v1/agent/rewrite",
		"/api/v1/agent/compose",
		// me, admin session and step-up (B1, B2)
		"/api/v1/me",
		"/api/v1/me/admin-session",
		"/api/v1/me/step-up",
		// mail extras (B3)
		"/api/v1/messages",
		"/api/v1/messages/counts",
		"/api/v1/messages/m1/snooze",
		"/api/v1/messages/m1/send-now",
		"/api/v1/messages/m1/notes/n1",
		"/api/v1/messages/m1/attachments/a1/save-to-drive",
		"/api/v1/scheduled",
		"/api/v1/follow-ups/f1",
		"/api/v1/templates/t1",
		// settings and remote images (B4)
		"/api/v1/settings/devices/d1",
		"/api/v1/settings/mailboxes/mb1",
		"/api/v1/settings/routing-rules/r1",
		"/api/v1/remote-images",
		// contacts (B5)
		"/api/v1/contacts/search",
		"/api/v1/contacts/avatar",
		// Drive (B6)
		"/api/v1/drive/items",
		"/api/v1/drive/items/i1/content",
		"/api/v1/drive/items/i1/shares",
		"/api/v1/drive/upload/u1",
		// administration (B7, B8, B9)
		"/api/v1/admin/accounts/a1/recovery",
		"/api/v1/admin/mailboxes/mb1/access",
		"/api/v1/admin/domains/d1/dns",
		"/api/v1/admin/routing-rules",
		"/api/v1/admin/system/webhooks/w1/deliveries/dl1/retry",
		"/api/v1/admin/system/backups/b1",
		// push registration and avatars (B10)
		"/api/mobile/push",
		"/api/mobile/avatar",
	]) {
		assert.equal(isAccessBypassPath(path), true, path);
	}
});

test("bypass matcher keeps the session routes the native routes mirror behind Access", () => {
	for (const path of [
		"/api/v1x/me",
		"/api/v1-admin/accounts",
		"/api/v1admin/system/general",
		"/api/mobilex/push",
		"/api/drive/items",
		"/api/templates",
		"/api/follow-ups",
		"/api/contacts",
		"/api/settings/devices",
		"/api/messages/m1/snooze",
		"/api/admin/system/general",
		"/api/admin/domains/d1/dns",
		"/api/accounts/a1",
		"/api/push/subscriptions",
	]) {
		assert.equal(isAccessBypassPath(path), false, path);
	}
});

test("bypass matcher compares the raw path, so encoded look-alikes stay protected", () => {
	assert.equal(isAccessBypassPath("/boo%6B/x"), false);
	assert.equal(isAccessBypassPath("/book%2Fx"), false);
	assert.equal(isAccessBypassPath("/api/inbound%2F..%2Fadmin"), false);
	assert.equal(isAccessBypassPath("/api/v%31/me"), false);
	assert.equal(isAccessBypassPath("/api/v1%2Fadmin%2Fsystem"), false);
});

test("every group has an id, a reason and rooted rules", () => {
	assert.equal(new Set(ACCESS_BYPASS_GROUPS.map((group) => group.id)).size, ACCESS_BYPASS_GROUPS.length);
	for (const group of ACCESS_BYPASS_GROUPS) {
		assert.ok(group.reason.length > 20, group.id);
		for (const rule of group.rules) {
			assert.match(rule.path, /^\/[^*]*[^/*]$/, `${group.id}: ${rule.path}`);
			assert.ok(rule.match === "exact" || rule.match === "prefix");
		}
	}
});

test("the setup script's bypass groups mirror src/lib/security/access-bypass.ts", () => {
	assert.deepEqual(
		BYPASS_GROUPS,
		ACCESS_BYPASS_GROUPS.map((group) => ({ id: group.id, rules: group.rules })),
	);
});

const domain = "mail.tarle.de";

test("the plan has a login app and a single bypass app holding every group's destinations", () => {
	const plan = buildPlan({ domain, email: "owner@example.com" });
	assert.equal(plan.length, 2);
	const [main, bypass] = plan;
	assert.deepEqual(main.destinations, [{ type: "public", uri: domain }]);
	assert.equal(main.session_duration, "24h");
	assert.deepEqual(main.policies, [{ name: "Owner", decision: "allow", include: [{ email: { email: "owner@example.com" } }] }]);
	assert.equal(bypass.name, `${domain} (public paths)`);
	assert.deepEqual(bypass.destinations.map((destination) => destination.uri), ACCESS_BYPASS_GROUPS.flatMap((group) => destinationsFor(domain, group.rules)));
	assert.equal(bypass.domain, bypass.destinations[0].uri);
	assert.deepEqual(bypass.policies, [{ name: "Bypass everyone", decision: "bypass", include: [{ everyone: {} }] }]);
});

test("prefix rules become the bare path and the wildcard form, exact rules one destination", () => {
	assert.deepEqual(destinationsFor(domain, [{ match: "prefix", path: "/book" }, { match: "exact", path: "/sw.js" }]), [`${domain}/book`, `${domain}/book/*`, `${domain}/sw.js`]);
});

test("dry run prints the planned calls for every bypass path and needs no credentials", () => {
	const result = spawnSync(process.execPath, [script, "--domain", domain, "--email", "owner@example.com", "--dry-run"], {
		encoding: "utf8",
		env: { PATH: process.env.PATH },
	});
	assert.equal(result.status, 0, result.stderr);
	const bodies = [...result.stdout.matchAll(/^ {2}body (.+)$/gm)].map((match) => JSON.parse(match[1]));
	assert.deepEqual(bodies, buildPlan({ domain, email: "owner@example.com" }));
	const printed = new Set(bodies.flatMap((body) => body.destinations.map((destination) => destination.uri)));
	for (const group of ACCESS_BYPASS_GROUPS) {
		for (const uri of destinationsFor(domain, group.rules)) assert.ok(printed.has(uri), uri);
	}
	assert.match(result.stdout, /^POST \/accounts\/<CF_ACCOUNT_ID>\/access\/apps/m);
});

test("the script rejects a bad domain, a bad email and unknown flags without calling the API", () => {
	assert.throws(() => parseArgs(["--nope"]), /Unknown argument/);
	assert.deepEqual(parseArgs(["--domain=mail.tarle.de", "--email", "a@b.de", "--dry-run"]), { dryRun: true, help: false, domain, email: "a@b.de" });
	for (const args of [["--domain", "not a host", "--email", "a@b.de", "--dry-run"], ["--domain", domain, "--email", "nope", "--dry-run"]]) {
		const result = spawnSync(process.execPath, [script, ...args], { encoding: "utf8", env: { PATH: process.env.PATH } });
		assert.equal(result.status, 1);
		assert.match(result.stderr, /--domain|--email/);
	}
});

test("a real run without credentials stops before any request", () => {
	const result = spawnSync(process.execPath, [script, "--domain", domain, "--email", "a@b.de"], { encoding: "utf8", env: { PATH: process.env.PATH } });
	assert.equal(result.status, 1);
	assert.match(result.stderr, /CF_ACCOUNT_ID and CLOUDFLARE_TOKEN or CF_ACCESS_API_TOKEN/);
});

test("a re-run finds apps created by hand under other names and keeps their names and policies", () => {
	const plan = buildPlan({ domain: "mail.example.com", email: "owner@example.com" });
	const dest = (...uris) => uris.map((uri) => ({ type: "public", uri }));
	const existing = [
		{ id: "other", name: "Other site", domain: "other.example.com", destinations: dest("other.example.com") },
		{ id: "login", name: "Mail – Login", domain: "mail.example.com", destinations: dest("mail.example.com"), policies: [{ id: "pol-owner", name: "Owner only", decision: "allow", precedence: 1 }] },
		{ id: "public", name: "Mail – public paths", domain: "mail.example.com/api/inbound", destinations: dest("mail.example.com/api/inbound", "mail.example.com/mcp"), policies: [{ id: "pol-bypass", name: "Public (Bypass)", decision: "bypass", precedence: 1 }] },
	];
	const [login, bypass] = planUpdates(plan, existing);
	assert.equal(login.existing.id, "login", "the hand-made login app was not found, so a duplicate would be created");
	assert.equal(bypass.existing.id, "public");
	assert.equal(login.payload.name, "Mail – Login", "a re-run renames the owner's app");
	assert.equal(bypass.payload.name, "Mail – public paths");
	assert.deepEqual(login.payload.policies, [{ id: "pol-owner", precedence: 1 }], "the owner's own sign-in policy must stay as it is");
	assert.deepEqual(bypass.payload.policies, [{ id: "pol-bypass", precedence: 1 }]);
	assert.deepEqual(bypass.payload.destinations, plan[1].destinations, "the bypass app gets the full path list");
});

test("a re-run updates apps the script created and creates the missing ones", () => {
	const plan = buildPlan({ domain: "mail.example.com", email: "owner@example.com" });
	const own = { id: "login", name: plan[0].name, domain: "mail.example.com", destinations: [{ type: "public", uri: "mail.example.com" }], policies: [{ id: "pol-1", name: "Owner", decision: "allow" }] };
	const [login, bypass] = planUpdates(plan, [own]);
	assert.equal(login.existing.id, "login");
	assert.equal(login.payload.policies[0].id, "pol-1");
	assert.equal(login.payload.policies[0].include[0].email.email, "owner@example.com", "the script's own policy is updated");
	assert.equal(bypass.existing, undefined);
	assert.equal(bypass.payload, plan[1]);
});

test("a re-run stops when two apps claim the same destinations", () => {
	const plan = buildPlan({ domain: "mail.example.com", email: "owner@example.com" });
	const twin = (id) => ({ id, name: id, domain: "mail.example.com", destinations: [{ type: "public", uri: "mail.example.com" }], policies: [] });
	assert.throws(() => planUpdates(plan, [twin("a"), twin("b")]), /more than one/);
});

test("an update keeps destinations and session settings the owner added by hand, so no host loses Access", () => {
	const plan = buildPlan({ domain: "mail.example.com", email: "owner@example.com" });
	const own = {
		id: "login",
		name: "Everything",
		domain: "mail.example.com",
		destinations: [{ type: "public", uri: "mail.example.com" }, { type: "public", uri: "admin.example.com" }],
		session_duration: "720h",
		app_launcher_visible: true,
		policies: [{ id: "pol-1", name: "Owner only", decision: "allow", precedence: 1 }],
	};
	const [login] = planUpdates(plan, [own]);
	assert.equal(login.existing.id, "login");
	const sent = login.payload.destinations.map((destination) => destination.uri);
	assert.ok(sent.includes("admin.example.com"), "the PUT would drop admin.example.com from Access and make it public");
	assert.ok(sent.includes("mail.example.com"));
	assert.equal(login.payload.session_duration, "720h");
	assert.equal(login.payload.app_launcher_visible, true);
});
