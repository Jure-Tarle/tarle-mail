#!/usr/bin/env node
// Creates or updates (idempotently) the Cloudflare Access applications that put a login in front of the app:
//   - one self-hosted application for the whole domain, with an Allow policy for one email (24 h session);
//   - one application with a Bypass (everyone) policy for all the paths that external services
//     and non-browser clients call (webhooks, public booking and share links, API-key clients, static assets).
// Usage: CF_ACCOUNT_ID=... CLOUDFLARE_TOKEN=... node scripts/setup-access.mjs --domain mail.example.com --email you@example.com [--team <name>] [--dry-run]
// The token needs "Access: Apps and Policies Edit". Reading the team domain also needs an Access organization read
// permission; without it the script still prints the AUD. The token is only sent to api.cloudflare.com and never printed.
import { pathToFileURL } from "node:url";

const API = "https://api.cloudflare.com/client/v4";
const SESSION_DURATION = "24h";

// Keep in sync with src/lib/security/access-bypass.ts; tests/access-bypass.test.mjs fails when they differ.
export const BYPASS_GROUPS = [
	{ id: "inbound-webhooks", rules: [{ match: "prefix", path: "/api/inbound" }] },
	{ id: "public-booking", rules: [{ match: "prefix", path: "/book" }, { match: "prefix", path: "/c" }, { match: "prefix", path: "/api/public/booking" }] },
	{ id: "public-links", rules: [{ match: "prefix", path: "/d" }, { match: "prefix", path: "/api/drive/public" }, { match: "prefix", path: "/api/shared-files" }] },
	{ id: "bimi-logos", rules: [{ match: "prefix", path: "/bimi" }] },
	{ id: "read-receipts", rules: [{ match: "prefix", path: "/api/i" }] },
	{ id: "calendar-feed", rules: [{ match: "exact", path: "/api/calendar/feed" }] },
	{
		id: "api-clients",
		rules: [
			{ match: "prefix", path: "/api/v1" },
			{ match: "prefix", path: "/api/calendar/events" },
			{ match: "prefix", path: "/mcp" },
			{ match: "prefix", path: "/jmap" },
			{ match: "exact", path: "/.well-known/jmap" },
			{ match: "exact", path: "/.well-known/apple-app-site-association" },
			{ match: "prefix", path: "/api/mobile" },
			{ match: "exact", path: "/api/auth/device" },
		],
	},
	{
		id: "mcp-oauth",
		rules: [
			{ match: "prefix", path: "/.well-known/oauth-protected-resource" },
			{ match: "exact", path: "/.well-known/oauth-authorization-server" },
			{ match: "exact", path: "/oauth/register" },
			{ match: "exact", path: "/oauth/token" },
		],
	},
	{
		id: "pwa-assets",
		rules: [
			{ match: "prefix", path: "/_next/static" },
			{ match: "prefix", path: "/locales" },
			{ match: "exact", path: "/manifest.webmanifest" },
			{ match: "exact", path: "/sw.js" },
			{ match: "exact", path: "/favicon.ico" },
			{ match: "exact", path: "/icon-48.png" },
			{ match: "exact", path: "/icon-96.png" },
			{ match: "exact", path: "/icon-192.png" },
			{ match: "exact", path: "/icon-512.png" },
			{ match: "exact", path: "/api/branding/icon" },
		],
	},
];

const HOSTNAME = /^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/;
const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;

/** Access matches a destination as host + path; a prefix rule needs the bare path and the `/*` form. */
export function destinationsFor(domain, rules) {
	return rules.flatMap((rule) => (rule.match === "prefix" ? [`${domain}${rule.path}`, `${domain}${rule.path}/*`] : [`${domain}${rule.path}`]));
}

function application(name, domain, destinations, policy) {
	return {
		name,
		type: "self_hosted",
		domain,
		destinations: destinations.map((uri) => ({ type: "public", uri })),
		session_duration: SESSION_DURATION,
		app_launcher_visible: false,
		policies: [policy],
	};
}

/**
 * The two applications this script manages: the login for the whole domain, and one Bypass application that
 * holds every public path of every group (the groups only document why each path is public).
 */
export function buildPlan({ domain, email }) {
	const main = application(`${domain} (login)`, domain, [domain], { name: "Owner", decision: "allow", include: [{ email: { email } }] });
	const destinations = BYPASS_GROUPS.flatMap((group) => destinationsFor(domain, group.rules));
	const bypass = application(`${domain} (public paths)`, destinations[0], destinations, { name: "Bypass everyone", decision: "bypass", include: [{ everyone: {} }] });
	return [main, bypass];
}

export function parseArgs(argv) {
	const args = { dryRun: false, help: false };
	for (let i = 0; i < argv.length; i++) {
		const [flag, inline] = argv[i].split(/=(.*)/s);
		if (flag === "--dry-run") args.dryRun = true;
		else if (flag === "--help" || flag === "-h") args.help = true;
		else if (flag === "--domain" || flag === "--email" || flag === "--team") args[flag.slice(2)] = inline ?? argv[++i];
		else throw new Error(`Unknown argument: ${flag}`);
	}
	return args;
}

class ApiError extends Error {}

const TEAM = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/;

/** Creates the Zero Trust organization (team domain) when the account has none yet. Needs Access: Organizations Edit. */
async function ensureOrganization(token, accountId, team) {
	try {
		const current = await call(token, "GET", `/accounts/${accountId}/access/organizations`);
		if (current.result?.auth_domain) {
			console.log(`Zero Trust organization exists: ${current.result.auth_domain}`);
			return;
		}
	} catch {
		// No organization yet (or no read access); try to create one below.
	}
	await call(token, "POST", `/accounts/${accountId}/access/organizations`, { name: team, auth_domain: `${team}.cloudflareaccess.com` });
	console.log(`Created Zero Trust organization: ${team}.cloudflareaccess.com`);
}

/** Adds the One-time PIN login method (a code sent by email) when the account has no login method yet. */
async function ensureOneTimePin(token, accountId) {
	const providers = await call(token, "GET", `/accounts/${accountId}/access/identity_providers`);
	if ((providers.result ?? []).length > 0) return;
	await call(token, "POST", `/accounts/${accountId}/access/identity_providers`, { name: "One-time PIN", type: "onetimepin", config: {} });
	console.log("Added the One-time PIN login method");
}

async function call(token, method, path, body) {
	const response = await fetch(`${API}${path}`, {
		method,
		headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
		body: body === undefined ? undefined : JSON.stringify(body),
	});
	const json = await response.json().catch(() => null);
	if (!response.ok || !json?.success) {
		const detail = (json?.errors ?? []).map((error) => `${error.code}: ${error.message}`).join("; ") || "no error detail";
		throw new ApiError(`${method} ${path} failed (HTTP ${response.status}): ${detail}`);
	}
	return json;
}

async function listApps(token, accountId) {
	const apps = [];
	for (let page = 1; ; page++) {
		const json = await call(token, "GET", `/accounts/${accountId}/access/apps?per_page=100&page=${page}`);
		apps.push(...json.result);
		if (page >= (json.result_info?.total_pages ?? 1)) return apps;
	}
}

const uris = (app) => new Set((app.destinations ?? []).map((destination) => destination.uri).concat(app.domain ?? []));

/**
 * Pairs each planned application with the one that already exists for it: by name, or else (an app set up by
 * hand under another name) by a shared destination, so a re-run never adds a second app for the same paths.
 * An existing app keeps its name. Its policies are updated when they are the script's own (same name); policies
 * the owner made (another name, same decision) are kept untouched by reference, so the sign-in rule never changes.
 */
export function planUpdates(plan, apps) {
	return plan.map((payload) => {
		let existing = apps.find((app) => app.name === payload.name);
		if (!existing) {
			const wanted = uris(payload);
			const matches = apps.filter((app) => [...uris(app)].some((uri) => wanted.has(uri)) && (payload.domain.includes("/") || uris(app).has(payload.domain)));
			if (matches.length > 1) throw new Error(`more than one Access application covers ${payload.domain}: ${matches.map((app) => app.name).join(", ")}. Merge them by hand, then re-run.`);
			existing = matches[0];
		}
		if (!existing) return { payload, existing };
		const policies = existing.policies ?? [];
		const ownPolicies = payload.policies.map((policy) => policies.find((candidate) => candidate.name === policy.name));
		const kept = policies.filter((candidate) => payload.policies.some((policy) => policy.decision === candidate.decision));
		const nextPolicies = ownPolicies.every(Boolean)
			? payload.policies.map((policy, index) => ({ ...policy, id: ownPolicies[index].id }))
			: kept.length
				? kept.map((policy) => ({ id: policy.id, precedence: policy.precedence ?? 1 }))
				: payload.policies;
		// A PUT replaces the whole app: keep every destination and session setting the owner already has, so an
		// update never takes a host or path out of Access (or out of the bypass list) behind the owner's back.
		const planned = new Set(payload.destinations.map((destination) => destination.uri));
		const destinations = [...payload.destinations, ...(existing.destinations ?? []).filter((destination) => !planned.has(destination.uri))];
		return {
			payload: {
				...payload,
				name: existing.name,
				destinations,
				session_duration: existing.session_duration ?? payload.session_duration,
				app_launcher_visible: existing.app_launcher_visible ?? payload.app_launcher_visible,
				policies: nextPolicies,
			},
			existing,
		};
	});
}

function printDryRun(accountId, plan) {
	console.log("Dry run: no API calls are made. The script would call, in order:");
	console.log(`GET /accounts/${accountId}/access/organizations   (team domain)`);
	console.log(`GET /accounts/${accountId}/access/apps            (find existing applications by name or by destination)`);
	for (const payload of plan) {
		console.log(`\n# ${payload.name}`);
		console.log(`POST /accounts/${accountId}/access/apps   (PUT /accounts/${accountId}/access/apps/<id> when an app with this name or destination exists; it keeps its name and hand-made policies)`);
		console.log(`  body ${JSON.stringify(payload)}`);
	}
}

async function run(args) {
	if (!args.domain || !HOSTNAME.test(args.domain.toLowerCase())) throw new Error("--domain must be a hostname such as mail.example.com");
	if (!args.email || !EMAIL.test(args.email)) throw new Error("--email must be the email address that may sign in");
	const domain = args.domain.toLowerCase();
	const plan = buildPlan({ domain, email: args.email });
	const accountId = process.env.CF_ACCOUNT_ID?.trim();
	const token = (process.env.CF_ACCESS_API_TOKEN || process.env.CLOUDFLARE_TOKEN)?.trim();
	if (args.dryRun) return printDryRun(accountId || "<CF_ACCOUNT_ID>", plan);
	if (!accountId || !token) throw new Error("Set CF_ACCOUNT_ID and CLOUDFLARE_TOKEN or CF_ACCESS_API_TOKEN (permission: Access: Apps and Policies Edit)");
	if (args.team !== undefined && !TEAM.test(args.team)) throw new Error("--team must be lowercase letters, digits and hyphens");

	if (args.team) await ensureOrganization(token, accountId, args.team);
	await ensureOneTimePin(token, accountId);

	const existing = await listApps(token, accountId);
	let mainAud = "";
	const updates = planUpdates(plan, existing);
	for (const [index, { payload, existing: current }] of updates.entries()) {
		const result = current
			? await call(token, "PUT", `/accounts/${accountId}/access/apps/${current.id}`, payload)
			: await call(token, "POST", `/accounts/${accountId}/access/apps`, payload);
		const keptPolicy = current && payload.policies.some((policy) => !policy.name);
		console.log(`${current ? "Updated" : "Created"}: ${payload.name}${keptPolicy ? " (its own policies kept unchanged)" : ""}`);
		if (index === 0) mainAud = result.result.aud;
	}

	let teamDomain = "<your team>.cloudflareaccess.com";
	try {
		teamDomain = (await call(token, "GET", `/accounts/${accountId}/access/organizations`)).result.auth_domain;
	} catch {
		console.log("Could not read the team domain (the token lacks Access organization read); find it under Zero Trust > Settings.");
	}
	console.log("\nSet these on the Worker (dashboard variables, or `wrangler secret put`), then redeploy:");
	console.log(`  CF_ACCESS_TEAM_DOMAIN=${teamDomain}`);
	console.log(`  CF_ACCESS_AUD=${mainAud}`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
	try {
		const args = parseArgs(process.argv.slice(2));
		if (args.help) {
			console.log("Usage: CF_ACCOUNT_ID=... CLOUDFLARE_TOKEN=... node scripts/setup-access.mjs --domain mail.example.com --email you@example.com [--team <name>] [--dry-run]");
		} else {
			await run(args);
		}
	} catch (error) {
		console.error(error instanceof Error ? error.message : String(error));
		process.exit(1);
	}
}
