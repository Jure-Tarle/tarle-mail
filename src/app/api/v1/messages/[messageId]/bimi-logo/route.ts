import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { getEnv } from "@/lib/cloudflare";
import { getMessageBimiLogo } from "@/lib/bimi/message-logo";

/** Same as `GET /api/messages/[messageId]/bimi-logo`: the sender's SVG logo, or 404. */
export async function GET(request: Request, { params }: { params: Promise<{ messageId: string }> }) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	return getMessageBimiLogo(env, auth.user, (await params).messageId, auth.mailboxIds);
}
