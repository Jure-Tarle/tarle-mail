import { NextResponse } from "next/server";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { messageOutsideKeyScope } from "@/lib/api/native-mailbox-scope";
import { getDb } from "@/db";
import { getEnv } from "@/lib/cloudflare";
import { armFollowUp, listFollowUpsResponse, loadSentMessage } from "@/lib/follow-ups/actions";

/** Same as `GET /api/follow-ups`, limited to the key's mailboxes. */
export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	return listFollowUpsResponse(env, auth.user, new URL(request.url).searchParams.get("mailboxId"), auth.mailboxIds);
}

/** `{ messageId, days }` arms a reminder on a sent message, like `PUT /api/messages/[id]/follow-up`. */
export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	const body = (await request.json().catch(() => null)) as { messageId?: unknown; days?: unknown } | null;
	if (typeof body?.messageId !== "string" || !body.messageId) return NextResponse.json({ error: "messageId is required" }, { status: 400 });
	const outside = await messageOutsideKeyScope(getDb(env), auth.mailboxIds, body.messageId);
	if (outside) return outside;
	const message = await loadSentMessage(env, auth.user, body.messageId);
	if (!message) return NextResponse.json({ error: "Message not found" }, { status: 404 });
	return armFollowUp(env, auth.user.id, message, body);
}
