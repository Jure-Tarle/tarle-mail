import { eq } from "drizzle-orm";
import { NextResponse } from "next/server";
import { z } from "zod";
import { getDb } from "@/db";
import { domains } from "@/db/schema";
import { BimiLogoError, getOwnLogoStatus, removeOwnLogo, saveOwnLogo } from "@/lib/bimi/own-logo";
import { BIMI_MAX_SVG_BYTES } from "@/lib/bimi/svg";
import { isUniqueConstraintError } from "@/lib/database-errors";
import type { DnsStatusSummary } from "@/lib/dns-status";
import { getDomainDnsView, summariseDomainDns } from "@/lib/domains/dns-view";
import { getDomainProvisioningError } from "@/lib/domains/errors";
import { checkDomainHealth, repairDomainHealth } from "@/lib/domains/health";
import { preflightDomain } from "@/lib/domains/preflight";
import { MxConflictError } from "@/lib/domains/receiving-dns";
import { addDomainForUser, getDomainForUser, listUserDomains, removeDomainForUser } from "@/lib/domains/service";
import { domainListOwnerIds } from "@/lib/domains/utils";
import { isOutboundProvider, MAX_FALLBACKS, parseFallbackList } from "@/lib/providers/config-utils";
import { getDomainTrackingHost, setDomainTrackingHost, TrackingHostsUnavailableError } from "@/lib/tracking/open-tracking";
import { normalizeTrackingHost } from "@/lib/tracking/open-tracking-utils";
import { addDomainSchema, setupDomainSchema } from "@/lib/validators";
import { denyUnlessManager, noStore, notFound, readJson, type DomainAdminContext } from "./admin-context";

/**
 * Domain administration handlers behind both the web session routes under `/api/domains/*` and the
 * native admin routes under `/api/v1/admin/domains/*`, so validation, checks and stored results
 * cannot drift. Provider choice and routing rules are in `admin-providers.ts` and `admin-routing-rules.ts`.
 */

export async function listDomains(ctx: DomainAdminContext, includeDns: boolean) {
	const { env, user } = ctx;
	const list = await listUserDomains(env, domainListOwnerIds(user));

	const dns: Record<string, DnsStatusSummary> = {};
	let domainViews = list;
	if (includeDns) {
		const results = await Promise.allSettled(
			list.map(async (domain) => {
				const { summary, sendingEnabled } = await summariseDomainDns(env, domain);
				return { id: domain.id, summary, sendingEnabled };
			}),
		);
		const sendingEnabledByDomain = new Map<string, boolean>();
		for (const r of results) {
			if (r.status === "fulfilled") {
				dns[r.value.id] = r.value.summary;
				sendingEnabledByDomain.set(r.value.id, r.value.sendingEnabled);
			}
		}
		domainViews = list.map((domain) => ({
			...domain,
			sendingEnabled: sendingEnabledByDomain.get(domain.id) ?? domain.sendingEnabled,
		}));
	}

	return NextResponse.json({ domains: domainViews, dns: includeDns ? dns : undefined });
}

export async function addDomain(ctx: DomainAdminContext) {
	const denied = denyUnlessManager(ctx, true);
	if (denied) return denied;
	const parsed = addDomainSchema.safeParse(await readJson(ctx.request));
	if (!parsed.success) {
		return NextResponse.json({ error: parsed.error.flatten() }, { status: 400 });
	}

	try {
		const result = await addDomainForUser(ctx.env, ctx.user.id, parsed.data.hostname, {
			enableRouting: parsed.data.enableRouting,
			enableSending: parsed.data.enableSending,
			replaceMxRecords: parsed.data.replaceMxRecords,
			skipDns: parsed.data.skipDns,
			receivingProvider: parsed.data.receivingProvider,
			sendingProvider: parsed.data.sendingProvider,
		});
		return NextResponse.json(result);
	} catch (err) {
		const failure = getDomainProvisioningError(err, "Failed to add domain");
		return NextResponse.json(
			{ error: failure.message, code: failure.code, ...(err instanceof MxConflictError ? { records: err.records } : {}) },
			{ status: failure.status },
		);
	}
}

export async function checkDomain(ctx: DomainAdminContext) {
	const parsed = setupDomainSchema.safeParse(await readJson(ctx.request));
	if (!parsed.success) {
		return NextResponse.json({ error: parsed.error.flatten() }, { status: 400 });
	}

	try {
		return NextResponse.json({ domain: await preflightDomain(ctx.env, parsed.data.hostname) });
	} catch (error) {
		const message = error instanceof Error ? error.message : "Domain check failed";
		return NextResponse.json({ error: message }, { status: 502 });
	}
}

export async function getDomain(ctx: DomainAdminContext, id: string) {
	const domain = await getDomainForUser(ctx.env, ctx.user.id, id);
	if (!domain) return notFound();
	return NextResponse.json({ domain });
}

/** Clears the "DNS skipped" warning once the operator has set the records themselves. */
export async function patchDomain(ctx: DomainAdminContext, id: string) {
	const denied = denyUnlessManager(ctx, true);
	if (denied) return denied;
	const body = (await readJson(ctx.request)) as { dnsSkipped?: unknown } | null;
	if (typeof body?.dnsSkipped !== "boolean") {
		return NextResponse.json({ error: "dnsSkipped must be a boolean" }, { status: 400 });
	}
	const domain = await getDomainForUser(ctx.env, ctx.user.id, id);
	if (!domain) return notFound();
	await getDb(ctx.env).update(domains).set({ dnsSkipped: body.dnsSkipped }).where(eq(domains.id, id));
	return NextResponse.json({ domain: { ...domain, dnsSkipped: body.dnsSkipped } });
}

export async function deleteDomain(ctx: DomainAdminContext, id: string) {
	const denied = denyUnlessManager(ctx, true);
	if (denied) return denied;
	try {
		await removeDomainForUser(ctx.env, ctx.user.id, id);
		return NextResponse.json({ ok: true });
	} catch (err) {
		const message = err instanceof Error ? err.message : "Failed to remove domain";
		return NextResponse.json({ error: message }, { status: 400 });
	}
}

export async function getDns(ctx: DomainAdminContext, id: string) {
	const domain = await getDomainForUser(ctx.env, ctx.user.id, id);
	if (!domain) return notFound();

	try {
		const dns = await getDomainDnsView(ctx.env, domain);
		return NextResponse.json({
			domain: { ...domain, sendingEnabled: dns.sendingEnabled },
			dns,
		});
	} catch (err) {
		const message = err instanceof Error ? err.message : "Failed to fetch DNS";
		return NextResponse.json({ error: message }, { status: 500 });
	}
}

/** Compares the domain's DNS and routing with what its providers need. Read-only. */
export async function getHealth(ctx: DomainAdminContext, id: string) {
	const denied = denyUnlessManager(ctx, false);
	if (denied) return denied;
	const domain = await getDomainForUser(ctx.env, ctx.user.id, id);
	if (!domain) return notFound();
	try {
		return NextResponse.json({ health: await checkDomainHealth(ctx.env, domain) }, { headers: noStore });
	} catch (err) {
		return NextResponse.json({ error: err instanceof Error ? err.message : "Health check failed" }, { status: 500 });
	}
}

const repairSchema = z.object({ keys: z.array(z.string().max(500)).min(1).max(50) });

/** Applies the repairs the admin confirmed, listed by the keys the health check returned. */
export async function repairHealth(ctx: DomainAdminContext, id: string) {
	const denied = denyUnlessManager(ctx, true);
	if (denied) return denied;
	const domain = await getDomainForUser(ctx.env, ctx.user.id, id);
	if (!domain) return notFound();
	const parsed = repairSchema.safeParse(await readJson(ctx.request));
	if (!parsed.success) return NextResponse.json({ error: "Choose at least one repair" }, { status: 400 });
	try {
		return NextResponse.json(await repairDomainHealth(ctx.env, domain, parsed.data.keys), { headers: noStore });
	} catch (err) {
		return NextResponse.json({ error: err instanceof Error ? err.message : "Repair failed" }, { status: 500 });
	}
}

const fallbackSchema = z.object({ fallback: z.array(z.string()).max(MAX_FALLBACKS) });

/** The providers tried, in order, when this domain's sending provider is over its limit or unavailable. */
export async function getFallback(ctx: DomainAdminContext, id: string) {
	const domain = await getDomainForUser(ctx.env, ctx.user.id, id);
	if (!domain) return notFound();
	const [row] = await getDb(ctx.env).select({ fallback: domains.sendingFallback }).from(domains).where(eq(domains.id, domain.id)).limit(1);
	return NextResponse.json({ fallback: parseFallbackList(row?.fallback, domain.sendingProvider) }, { headers: noStore });
}

/** Replaces the ordered fallback list. The domain's own provider is not a fallback for itself. */
export async function putFallback(ctx: DomainAdminContext, id: string) {
	const denied = denyUnlessManager(ctx, true);
	if (denied) return denied;
	const domain = await getDomainForUser(ctx.env, ctx.user.id, id);
	if (!domain) return notFound();
	const parsed = fallbackSchema.safeParse(await readJson(ctx.request));
	if (!parsed.success || !parsed.data.fallback.every(isOutboundProvider)) return NextResponse.json({ error: "Unknown sending provider" }, { status: 400 });
	const fallback = parseFallbackList(JSON.stringify(parsed.data.fallback), domain.sendingProvider);
	await getDb(ctx.env).update(domains).set({ sendingFallback: JSON.stringify(fallback) }).where(eq(domains.id, domain.id));
	return NextResponse.json({ fallback }, { headers: noStore });
}

const MIGRATION_REQUIRED = { error: "Apply pending database migrations first", code: "MIGRATION_REQUIRED" };

export async function getTracking(ctx: DomainAdminContext, id: string) {
	const denied = denyUnlessManager(ctx, false);
	if (denied) return denied;
	const domain = await getDomainForUser(ctx.env, ctx.user.id, id);
	if (!domain) return notFound();
	try {
		return NextResponse.json({ hostname: await getDomainTrackingHost(ctx.env, id), available: true });
	} catch (error) {
		if (error instanceof TrackingHostsUnavailableError) return NextResponse.json({ hostname: null, available: false });
		throw error;
	}
}

/** Sets (or clears, with an empty hostname) the host that serves this domain's read-receipt pixels. */
export async function putTracking(ctx: DomainAdminContext, id: string) {
	const denied = denyUnlessManager(ctx, true);
	if (denied) return denied;
	const domain = await getDomainForUser(ctx.env, ctx.user.id, id);
	if (!domain) return notFound();

	const body = (await readJson(ctx.request)) as { hostname?: unknown } | null;
	if (body?.hostname !== null && typeof body?.hostname !== "string") {
		return NextResponse.json({ error: "hostname must be a string or null" }, { status: 400 });
	}
	let hostname: string | null = null;
	if (body.hostname?.trim()) {
		const normalized = normalizeTrackingHost(body.hostname, domain.hostname);
		if ("error" in normalized) {
			return NextResponse.json({ error: normalized.error === "outsideDomain" ? `Use ${domain.hostname} or one of its subdomains` : "Enter a valid hostname", code: normalized.error }, { status: 400 });
		}
		hostname = normalized.hostname;
	}
	try {
		await setDomainTrackingHost(ctx.env, id, hostname);
	} catch (error) {
		if (error instanceof TrackingHostsUnavailableError) return NextResponse.json(MIGRATION_REQUIRED, { status: 409 });
		if (isUniqueConstraintError(error)) return NextResponse.json({ error: "Another domain already uses this hostname" }, { status: 409 });
		throw error;
	}
	return NextResponse.json({ hostname, available: true });
}

const originOf = (ctx: DomainAdminContext) => ctx.env.APP_URL?.trim().replace(/\/+$/, "") || new URL(ctx.request.url).origin;

async function authorizeBimi(ctx: DomainAdminContext, id: string, mutation: boolean) {
	const denied = denyUnlessManager(ctx, mutation);
	if (denied) return { error: denied } as const;
	const domain = await getDomainForUser(ctx.env, ctx.user.id, id);
	if (!domain) return { error: notFound() } as const;
	return { domain, origin: originOf(ctx), error: null } as const;
}

/** The domain's own BIMI logo and what its DNS needs for mail apps to show it. */
export async function getBimi(ctx: DomainAdminContext, id: string) {
	const auth = await authorizeBimi(ctx, id, false);
	if (auth.error) return auth.error;
	return NextResponse.json(await getOwnLogoStatus(ctx.env, auth.domain, auth.origin), { headers: noStore });
}

/** Stores a square SVG Tiny PS logo and points the domain's default._bimi record at it. */
export async function putBimi(ctx: DomainAdminContext, id: string) {
	const auth = await authorizeBimi(ctx, id, true);
	if (auth.error) return auth.error;
	// A logo can only be valid within the limit, so a larger body is refused before it is read.
	if (Number(ctx.request.headers.get("content-length") ?? 0) > BIMI_MAX_SVG_BYTES * 2) {
		return NextResponse.json({ error: "The logo is larger than 32 KB, the size mail apps accept." }, { status: 413 });
	}
	const body = (await readJson(ctx.request)) as { svg?: unknown } | null;
	if (typeof body?.svg !== "string" || !body.svg.trim()) return NextResponse.json({ error: "svg must be the text of an SVG file" }, { status: 400 });
	try {
		return NextResponse.json(await saveOwnLogo(ctx.env, auth.domain, auth.origin, body.svg), { headers: noStore });
	} catch (error) {
		if (error instanceof BimiLogoError) return NextResponse.json({ error: error.message }, { status: 400 });
		throw error;
	}
}

export async function deleteBimi(ctx: DomainAdminContext, id: string) {
	const auth = await authorizeBimi(ctx, id, true);
	if (auth.error) return auth.error;
	try {
		return NextResponse.json(await removeOwnLogo(ctx.env, auth.domain, auth.origin), { headers: noStore });
	} catch (error) {
		return NextResponse.json({ error: error instanceof Error ? error.message : "The DNS record could not be removed" }, { status: 502 });
	}
}
