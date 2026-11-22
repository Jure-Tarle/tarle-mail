import { NextResponse } from "next/server";
import { z } from "zod";
import { noStore } from "@/lib/providers/access";
import { isOutboundProvider } from "@/lib/providers/config-utils";
import { setProviderLimit } from "@/lib/providers/quota";
import { getProviderStatuses } from "@/lib/providers/status";

/** Provider status and sending caps behind `/api/admin/providers` and `/api/v1/admin/system/providers`. */
export const providerLimitSchema = z.object({ daily: z.number().int().positive().nullable(), monthly: z.number().int().positive().nullable() });

export async function getProviderStatus(env: CloudflareEnv, provider: string) {
	return (await getProviderStatuses(env)).find((status) => status.provider === provider);
}

/** Every sending provider's state: set up or not, a masked summary, its caps and what it has sent. No secrets. */
export async function listProviders(env: CloudflareEnv) {
	return NextResponse.json({ providers: await getProviderStatuses(env) }, { headers: noStore });
}

/**
 * Native apps only change a provider's sending caps: `{ limit: { daily, monthly } }`. Credentials never
 * travel through the native API, so a body that carries them (or anything else) is refused.
 */
export async function updateProviderLimit(env: CloudflareEnv, provider: string, request: Request) {
	if (!isOutboundProvider(provider)) return NextResponse.json({ error: "Unknown provider" }, { status: 404 });
	const body = await request.json().catch(() => null);
	if (body && typeof body === "object" && "credentials" in body) return NextResponse.json({ error: "Provider credentials can only be set in the web app" }, { status: 400 });
	const parsed = z.object({ limit: providerLimitSchema }).strict().safeParse(body);
	if (!parsed.success) return NextResponse.json({ error: "Nothing to save" }, { status: 400 });
	await setProviderLimit(env, provider, parsed.data.limit);
	return NextResponse.json({ status: await getProviderStatus(env, provider) }, { headers: noStore });
}
