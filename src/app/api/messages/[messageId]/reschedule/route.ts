import { NextResponse } from "next/server";
import { getCurrentUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { rescheduleMessage } from "@/lib/messages/extras";
import type { RescheduleMessagePayload } from "./types";

export async function POST(
	request: Request,
	{ params }: { params: Promise<{ messageId: string }> },
) {
	const { messageId } = await params;
	const env = getEnv();
	const user = await getCurrentUser(env, request);
	if (!user) return NextResponse.json({ error: "Unauthorized" }, { status: 401 });

	const payload = (await request.json().catch(() => null)) as RescheduleMessagePayload | null;
	return rescheduleMessage(env, user, messageId, payload?.scheduledAt, null);
}
