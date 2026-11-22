import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { snoozeMessage, unsnoozeMessage } from "@/lib/messages/extras";

export async function POST(
	request: Request,
	{ params }: { params: Promise<{ messageId: string }> },
) {
	const { messageId } = await params;
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;

	const payload = (await request.json().catch(() => null)) as { snoozedUntil?: unknown } | null;
	return snoozeMessage(env, auth.user, messageId, payload?.snoozedUntil, auth.mailboxIds);
}

export async function DELETE(
	request: Request,
	{ params }: { params: Promise<{ messageId: string }> },
) {
	const { messageId } = await params;
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;

	return unsnoozeMessage(env, auth.user, messageId, auth.mailboxIds);
}
