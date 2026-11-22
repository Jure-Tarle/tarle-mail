import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { getEnv } from "@/lib/cloudflare";
import { getMessageAuthentication } from "@/lib/email/message-authentication";

/** Same as `GET /api/messages/[messageId]/authentication`. */
export async function GET(request: Request, { params }: { params: Promise<{ messageId: string }> }) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	return getMessageAuthentication(env, auth.user, (await params).messageId, auth.mailboxIds);
}
