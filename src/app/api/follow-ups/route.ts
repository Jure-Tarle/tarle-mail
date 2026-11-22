import { NextResponse } from "next/server";
import { getCurrentUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { listFollowUpsResponse } from "@/lib/follow-ups/actions";

/** Reminders of the signed-in user that came due without a reply. */
export async function GET(request: Request) {
	const env = getEnv();
	const user = await getCurrentUser(env, request);
	if (!user) return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
	return listFollowUpsResponse(env, user, new URL(request.url).searchParams.get("mailboxId"));
}
