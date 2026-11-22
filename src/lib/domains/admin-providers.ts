import { eq } from "drizzle-orm";
import { NextResponse } from "next/server";
import { z } from "zod";
import { getDb } from "@/db";
import { domains } from "@/db/schema";
import { getAwsConfig } from "@/lib/aws/config";
import { getSesIdentity } from "@/lib/aws/ses";
import { getSesReceivingView } from "@/lib/aws/ses-receiving";
import { removeSesSending } from "@/lib/aws/ses-sending";
import { adoptCloudflareZone } from "@/lib/domains/adopt-zone";
import { findCloudflareSending, removeCloudflareSending } from "@/lib/domains/cloudflare-sending";
import { setupDomainDnsRecord } from "@/lib/domains/dns-setup";
import { isManualZone } from "@/lib/domains/provision";
import { receivingPresence, removeReceiving, setupReceiving } from "@/lib/domains/receiving";
import { MxConflictError } from "@/lib/domains/receiving-dns";
import { getResendDomainStatus, removeResendConfig } from "@/lib/domains/resend-domain";
import { getResendReceivingView } from "@/lib/domains/resend-receiving";
import { getDomainForUser } from "@/lib/domains/service";
import { denyUnlessManager, noStore, notFound, readJson, rejectCredentials, type DomainAdminContext } from "./admin-context";

/**
 * Sending and receiving provider choice for a domain: handlers behind `/api/domains/[id]/sending`,
 * `receiving` and `receiving/[provider]` and their `/api/v1/admin/domains/*` twins. Native requests
 * never carry provider credentials; those are entered in the web administration.
 */

const sendingSchema = z.object({ provider: z.enum(["none", "cloudflare", "resend", "ses", "brevo", "mailjet", "smtp"]), replaceMx: z.boolean().optional() });

/**
 * Chooses what sends mail for this domain. Receiving is unaffected, except that
 * Cloudflare sending refuses while another service's MX records exist: that is a
 * 409 MX_CONFLICT (the choice is still saved) until the caller retries with replaceMx.
 */
export async function putSending(ctx: DomainAdminContext, id: string) {
	const { env, user } = ctx;
	const denied = denyUnlessManager(ctx, true);
	if (denied) return denied;
	let domain = await getDomainForUser(env, user.id, id);
	if (!domain) return notFound();
	const body = await readJson(ctx.request);
	const noCredentials = rejectCredentials(ctx, body);
	if (noCredentials) return noCredentials;
	const parsed = sendingSchema.safeParse(body);
	if (!parsed.success) return NextResponse.json({ error: "Unknown sending provider" }, { status: 400 });
	const { provider, replaceMx } = parsed.data;

	if (provider === "cloudflare" && isManualZone(domain.zoneId)) {
		// DNS was skipped when the domain was added: attach the real zone before enabling.
		try { domain = await adoptCloudflareZone(env, domain); }
		catch (error) { return NextResponse.json({ error: error instanceof Error ? error.message : "Could not find the Cloudflare zone" }, { status: 502 }); }
	}

	await getDb(env)
		.update(domains)
		.set({ sendingProvider: provider, sendingRequested: provider === "cloudflare" ? true : domain.sendingRequested })
		.where(eq(domains.id, domain.id));

	let warning: string | undefined;
	if (provider === "cloudflare" && !isManualZone(domain.zoneId)) {
		// Enable the zone's sending subdomain right away; failure is reported but the
		// choice is kept so the setup buttons on the domain page can finish the job.
		try { await setupDomainDnsRecord(env, { ...domain, sendingProvider: provider }, "dkim", { replaceMx }); }
		catch (error) {
			if (error instanceof MxConflictError) return NextResponse.json({ error: error.message, code: error.code, records: error.records }, { status: 409 });
			warning = error instanceof Error ? error.message : "Could not enable Cloudflare sending";
		}
	}
	const updated = await getDomainForUser(env, user.id, id);
	return NextResponse.json({ domain: updated, warning }, { headers: noStore });
}

async function sesSendingStatus(env: CloudflareEnv, hostname: string) {
	const config = await getAwsConfig(env);
	if (!config) return null;
	try { return await getSesIdentity(config, hostname); } catch { return null; }
}

/** Which providers have leftover configuration for this domain (null = could not tell). */
export async function getSending(ctx: DomainAdminContext, id: string) {
	const { env, user } = ctx;
	const domain = await getDomainForUser(env, user.id, id);
	if (!domain) return notFound();
	const [cloudflare, resendStatus, ses] = await Promise.all([
		findCloudflareSending(env, domain),
		getResendDomainStatus(env, domain),
		sesSendingStatus(env, domain.hostname),
	]);
	const resend = resendStatus === null ? null : resendStatus !== "not_registered";
	return NextResponse.json({ cloudflare: !!cloudflare, resend, resendStatus, ses: ses === null ? null : ses.registered, sesVerified: ses?.verified ?? null }, { headers: noStore });
}

const removeSendingSchema = z.object({ target: z.enum(["cloudflare", "resend", "ses"]) });

/** Removes the config of a provider this domain is not using. */
export async function deleteSending(ctx: DomainAdminContext, id: string) {
	const { env, user } = ctx;
	const denied = denyUnlessManager(ctx, true);
	if (denied) return denied;
	const domain = await getDomainForUser(env, user.id, id);
	if (!domain) return notFound();
	const parsed = removeSendingSchema.safeParse(await readJson(ctx.request));
	if (!parsed.success) return NextResponse.json({ error: "Unknown provider" }, { status: 400 });
	if (parsed.data.target === domain.sendingProvider) {
		return NextResponse.json({ error: "Switch to another provider before removing this one" }, { status: 400 });
	}
	try {
		if (parsed.data.target === "cloudflare") await removeCloudflareSending(env, domain);
		else if (parsed.data.target === "resend") await removeResendConfig(env, domain);
		else await removeSesSending(env, domain);
		return NextResponse.json({ ok: true });
	} catch (error) {
		return NextResponse.json({ error: error instanceof Error ? error.message : "Could not remove configuration" }, { status: 502 });
	}
}

const receivingSchema = z.object({ provider: z.enum(["none", "cloudflare", "resend", "ses"]) });

/** Chooses which provider receives mail for this domain. DNS is changed by that provider's own Setup. */
export async function putReceiving(ctx: DomainAdminContext, id: string) {
	const { env, user } = ctx;
	const denied = denyUnlessManager(ctx, true);
	if (denied) return denied;
	const domain = await getDomainForUser(env, user.id, id);
	if (!domain) return notFound();
	const body = await readJson(ctx.request);
	const noCredentials = rejectCredentials(ctx, body);
	if (noCredentials) return noCredentials;
	const parsed = receivingSchema.safeParse(body);
	if (!parsed.success) return NextResponse.json({ error: "Unknown receiving provider" }, { status: 400 });
	await getDb(env).update(domains).set({ receivingProvider: parsed.data.provider }).where(eq(domains.id, domain.id));
	return NextResponse.json({ domain: await getDomainForUser(env, user.id, id) }, { headers: noStore });
}

/** Which providers still have receiving configuration for this domain. */
export async function getReceiving(ctx: DomainAdminContext, id: string) {
	const domain = await getDomainForUser(ctx.env, ctx.user.id, id);
	if (!domain) return notFound();
	return NextResponse.json(await receivingPresence(ctx.env, domain), { headers: noStore });
}

const removeReceivingSchema = z.object({ target: z.enum(["cloudflare", "resend", "ses"]) });

/** Removes the configuration of a provider this domain is not receiving through. */
export async function deleteReceiving(ctx: DomainAdminContext, id: string) {
	const { env, user } = ctx;
	const denied = denyUnlessManager(ctx, true);
	if (denied) return denied;
	const domain = await getDomainForUser(env, user.id, id);
	if (!domain) return notFound();
	const parsed = removeReceivingSchema.safeParse(await readJson(ctx.request));
	if (!parsed.success) return NextResponse.json({ error: "Unknown provider" }, { status: 400 });
	if (parsed.data.target === domain.receivingProvider) return NextResponse.json({ error: "Switch to another provider before removing this one" }, { status: 400 });
	try {
		await removeReceiving(env, domain, parsed.data.target);
		return NextResponse.json({ ok: true });
	} catch (error) {
		return NextResponse.json({ error: error instanceof Error ? error.message : "Could not remove configuration" }, { status: 502 });
	}
}

const providerSchema = z.enum(["cloudflare", "resend", "ses"]);

const originOf = (ctx: DomainAdminContext) => ctx.env.APP_URL?.trim() || new URL(ctx.request.url).origin;

/** Setup status for a receiving provider: a checklist of what exists and what is missing. */
export async function getReceivingSetup(ctx: DomainAdminContext, id: string, rawProvider: string) {
	const { env, user } = ctx;
	const domain = await getDomainForUser(env, user.id, id);
	if (!domain) return notFound();
	const provider = providerSchema.safeParse(rawProvider);
	if (!provider.success || provider.data === "cloudflare") return NextResponse.json({ error: "Unknown provider" }, { status: 400 });
	try {
		if (provider.data === "ses") {
			if (!(await getAwsConfig(env))) return NextResponse.json({ credentials: false, view: null }, { headers: noStore });
			return NextResponse.json({ credentials: true, view: await getSesReceivingView(env, domain) }, { headers: noStore });
		}
		return NextResponse.json({ credentials: true, view: await getResendReceivingView(env, domain, originOf(ctx)) }, { headers: noStore });
	} catch (error) {
		return NextResponse.json({ error: error instanceof Error ? error.message : "Could not reach the provider" }, { status: 502 });
	}
}

/** Creates what the provider needs and points the domain's MX at it. 409 MX_CONFLICT asks the caller to confirm replacing other MX records. */
export async function postReceivingSetup(ctx: DomainAdminContext, id: string, rawProvider: string) {
	const { env, user } = ctx;
	const denied = denyUnlessManager(ctx, true);
	if (denied) return denied;
	const domain = await getDomainForUser(env, user.id, id);
	if (!domain) return notFound();
	const provider = providerSchema.safeParse(rawProvider);
	if (!provider.success) return NextResponse.json({ error: "Unknown provider" }, { status: 400 });
	const body = (await ctx.request.json().catch(() => ({}))) as { replaceMx?: boolean } | null;
	const noCredentials = rejectCredentials(ctx, body);
	if (noCredentials) return noCredentials;
	try {
		await setupReceiving(env, domain, provider.data, originOf(ctx), { replaceMx: body?.replaceMx === true });
		return NextResponse.json({ ok: true }, { headers: noStore });
	} catch (error) {
		if (error instanceof MxConflictError) return NextResponse.json({ error: error.message, code: error.code, records: error.records }, { status: 409 });
		return NextResponse.json({ error: error instanceof Error ? error.message : "Setup failed" }, { status: 502 });
	}
}
