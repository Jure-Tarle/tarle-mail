import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import * as mailbox from "@/lib/settings/mailbox-settings";

export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	return mailbox.getMailboxPreferences(env, auth.user, auth.mailboxIds);
}
