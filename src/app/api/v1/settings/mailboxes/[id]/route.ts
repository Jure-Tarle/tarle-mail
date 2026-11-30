import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { getMailboxSettings, updateMailboxSettings } from "@/lib/settings/mailbox-settings";

type RouteParams = { params: Promise<{ id: string }> };

export async function GET(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	return getMailboxSettings(env, auth.user, id, auth.mailboxIds);
}

/** Display name, signature and auto-reply only; storage and send limits and domain routing stay web and admin. */
export async function PATCH(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	return updateMailboxSettings(env, auth.user, id, request, { native: true, allowed: auth.mailboxIds });
}
