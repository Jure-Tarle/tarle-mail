import { NextResponse } from "next/server";
import { getCurrentUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { snoozeMessage, unsnoozeMessage } from "@/lib/messages/extras";
import type { SnoozeMessagePayload } from "./types";

export async function POST(
	request: Request,
	{ params }: { params: Promise<{ messageId: string }> },
) {
	const { messageId } = await params;
	const env = getEnv();
	const user = await getCurrentUser(env, request);
	if (!user) return NextResponse.json({ error: "Unauthorized" }, { status: 401 });

	const payload = (await request.json()) as SnoozeMessagePayload;
	return snoozeMessage(env, user, messageId, payload.snoozedUntil, null);
}

export async function DELETE(
	request: Request,
	{ params }: { params: Promise<{ messageId: string }> },
) {
	const { messageId } = await params;
	const env = getEnv();
	const user = await getCurrentUser(env, request);
	if (!user) return NextResponse.json({ error: "Unauthorized" }, { status: 401 });

	return unsnoozeMessage(env, user, messageId, null);
}
