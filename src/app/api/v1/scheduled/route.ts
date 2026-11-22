import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { listMessages } from "@/lib/messages/list";

/** The scheduled sends: `GET /api/messages?scheduled=true`, with each row's `scheduledAt`. */
export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;

	const params = new URL(request.url).searchParams;
	params.delete("snoozed");
	params.set("scheduled", "true");
	return listMessages(env, auth.user, request, params, auth.mailboxIds);
}
