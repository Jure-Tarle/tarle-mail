import { NextResponse } from "next/server";
import { getCurrentUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { armFollowUp, loadSentMessage } from "@/lib/follow-ups/actions";
import { getMessageFollowUp, updateFollowUp } from "@/lib/follow-ups/service";

type RouteContext = { params: Promise<{ messageId: string }> };

/** The signed-in user and the sent message, when they may read it. Reminders are personal to the user. */
async function loadSession(request: Request, context: RouteContext) {
	const { messageId } = await context.params;
	const env = getEnv();
	const user = await getCurrentUser(env, request);
	if (!user) return { error: NextResponse.json({ error: "Unauthorized" }, { status: 401 }) };
	const message = await loadSentMessage(env, user, messageId);
	if (!message) return { error: NextResponse.json({ error: "Message not found" }, { status: 404 }) };
	return { env, user, message };
}

export async function GET(request: Request, context: RouteContext) {
	const loaded = await loadSession(request, context);
	if ("error" in loaded) return loaded.error;
	if (loaded.message.direction !== "outbound") return NextResponse.json({ followUp: null });
	return NextResponse.json({ followUp: await getMessageFollowUp(loaded.env, loaded.user.id, loaded.message.id) });
}

export async function PUT(request: Request, context: RouteContext) {
	const loaded = await loadSession(request, context);
	if ("error" in loaded) return loaded.error;
	const body = (await request.json().catch(() => null)) as { days?: unknown } | null;
	return armFollowUp(loaded.env, loaded.user.id, loaded.message, body);
}

export async function DELETE(request: Request, context: RouteContext) {
	const loaded = await loadSession(request, context);
	if ("error" in loaded) return loaded.error;
	const followUp = await getMessageFollowUp(loaded.env, loaded.user.id, loaded.message.id);
	if (followUp) await updateFollowUp(loaded.env, loaded.user.id, followUp.id, { action: "dismiss" });
	return NextResponse.json({ ok: true });
}
