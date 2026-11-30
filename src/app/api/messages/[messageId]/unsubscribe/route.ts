import { NextResponse } from "next/server";
import { getCurrentUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { unsubscribeMessage } from "@/lib/email/unsubscribe-action";
import type { UnsubscribePayload, UnsubscribeRouteParams } from "./types";

/** Acts on the message's own List-Unsubscribe data; the logic lives in `unsubscribeMessage`. */
export async function POST(request: Request, { params }: UnsubscribeRouteParams) {
	const { messageId } = await params;
	const env = getEnv();
	const user = await getCurrentUser(env, request);
	if (!user) return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
	const payload = (await request.json().catch(() => ({}))) as UnsubscribePayload;
	return unsubscribeMessage(env, user, messageId, payload);
}
