import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import * as mailbox from "@/lib/settings/mailbox-settings";

export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	return mailbox.listRoutingRules(env, auth.user, new URL(request.url).searchParams.get("mailboxId"), auth.mailboxIds);
}

export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	return mailbox.createRoutingRule(env, auth.user, request, auth.mailboxIds);
}
