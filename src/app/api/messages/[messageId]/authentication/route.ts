import { NextResponse } from "next/server";
import { getCurrentUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { getMessageAuthentication } from "@/lib/email/message-authentication";
import type { MessageAuthenticationRouteParams } from "./types";

export async function GET(request: Request, { params }: MessageAuthenticationRouteParams) {
	const env = getEnv();
	const user = await getCurrentUser(env, request);
	if (!user) return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
	return getMessageAuthentication(env, user, (await params).messageId);
}
