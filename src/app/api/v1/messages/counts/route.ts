import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { getMessageCounts } from "@/lib/messages/counts";

export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;

	return getMessageCounts(env, auth.user, new URL(request.url).searchParams.get("mailboxId"), auth.mailboxIds);
}
