import { getEnv } from "@/lib/cloudflare";
import { requireUser } from "@/lib/auth/cookies";
import { createRoutingRule, listRoutingRules } from "@/lib/settings/mailbox-settings";

export async function GET(request: Request) {
	const env = getEnv();
	const user = await requireUser(env, request);
	return listRoutingRules(env, user, new URL(request.url).searchParams.get("mailboxId"));
}

export async function POST(request: Request) {
	const env = getEnv();
	const user = await requireUser(env, request);
	return createRoutingRule(env, user, request);
}
