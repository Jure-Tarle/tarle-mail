import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { getEnv } from "@/lib/cloudflare";
import { unsubscribeMessage } from "@/lib/email/unsubscribe-action";

/** Same as `POST /api/messages/[messageId]/unsubscribe`: `{ action?, previewOnly? }`. */
export async function POST(request: Request, { params }: { params: Promise<{ messageId: string }> }) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	const body = await request.json().catch(() => null);
	const payload = body && typeof body === "object" ? body : {};
	return unsubscribeMessage(env, auth.user, (await params).messageId, payload, auth.mailboxIds);
}
