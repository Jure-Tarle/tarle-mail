import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { getEnv } from "@/lib/cloudflare";
import { getMessageOpens } from "@/lib/tracking/message-opens";

/** Same as `GET /api/messages/[messageId]/opens`: who opened a sent message. */
export async function GET(request: Request, { params }: { params: Promise<{ messageId: string }> }) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	return getMessageOpens(env, auth.user, (await params).messageId, auth.mailboxIds);
}
