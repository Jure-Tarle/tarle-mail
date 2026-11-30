import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { rescheduleMessage } from "@/lib/messages/extras";

export async function POST(
	request: Request,
	{ params }: { params: Promise<{ messageId: string }> },
) {
	const { messageId } = await params;
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;

	const payload = (await request.json().catch(() => null)) as { scheduledAt?: unknown } | null;
	return rescheduleMessage(env, auth.user, messageId, payload?.scheduledAt, auth.mailboxIds);
}
