import { NextResponse } from "next/server";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { getEnv } from "@/lib/cloudflare";
import { isFollowUpInMailboxes, patchFollowUp } from "@/lib/follow-ups/actions";

type RouteContext = { params: Promise<{ id: string }> };

/** Same as `PATCH /api/follow-ups/[id]`: `{ action: "dismiss" }` or `{ action: "snooze", days }`. */
export async function PATCH(request: Request, { params }: RouteContext) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	const { id } = await params;
	if (auth.mailboxIds && !(await isFollowUpInMailboxes(env, auth.user.id, id, auth.mailboxIds))) {
		return NextResponse.json({ error: "Reminder not found" }, { status: 404 });
	}
	const body = (await request.json().catch(() => null)) as { action?: unknown; days?: unknown } | null;
	return patchFollowUp(env, auth.user.id, id, body);
}

/** Closes a reminder, like `{ action: "dismiss" }`. */
export async function DELETE(request: Request, { params }: RouteContext) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	const { id } = await params;
	if (auth.mailboxIds && !(await isFollowUpInMailboxes(env, auth.user.id, id, auth.mailboxIds))) {
		return NextResponse.json({ error: "Reminder not found" }, { status: 404 });
	}
	return patchFollowUp(env, auth.user.id, id, { action: "dismiss" });
}
