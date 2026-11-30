import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import * as mailbox from "@/lib/settings/mailbox-settings";

export async function PUT(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	return mailbox.saveColor(env, auth.user, request, auth.mailboxIds);
}
