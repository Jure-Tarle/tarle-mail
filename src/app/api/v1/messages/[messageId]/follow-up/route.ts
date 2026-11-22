import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { messageOutsideKeyScope } from "@/lib/api/native-mailbox-scope";
import { getEnv } from "@/lib/cloudflare";
import { armFollowUp, loadSentMessage } from "@/lib/follow-ups/actions";

/** `{ days }` arms (or re-arms) a reminder on a sent message, like `PUT /api/messages/[id]/follow-up`. */
export async function POST(request: Request, { params }: { params: Promise<{ messageId: string }> }) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	const { messageId } = await params;
	const outside = await messageOutsideKeyScope(getDb(env), auth.mailboxIds, messageId);
	if (outside) return outside;
	const message = await loadSentMessage(env, auth.user, messageId);
	if (!message) return NextResponse.json({ error: "Message not found" }, { status: 404 });
	const body = (await request.json().catch(() => null)) as { days?: unknown } | null;
	return armFollowUp(env, auth.user.id, message, body);
}
