import { NextResponse } from "next/server";
import { getCurrentUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { patchFollowUp } from "@/lib/follow-ups/actions";

/** `{ action: "dismiss" }` closes a reminder; `{ action: "snooze", days }` brings it back later. */
export async function PATCH(request: Request, { params }: { params: Promise<{ id: string }> }) {
	const { id } = await params;
	const env = getEnv();
	const user = await getCurrentUser(env, request);
	if (!user) return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
	const body = (await request.json().catch(() => null)) as { action?: unknown; days?: unknown } | null;
	return patchFollowUp(env, user.id, id, body);
}
