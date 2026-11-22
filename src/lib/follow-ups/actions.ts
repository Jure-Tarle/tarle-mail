import { and, eq, inArray } from "drizzle-orm";
import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { followUps, messages } from "@/db/schema";
import { isMailboxInKeyScope } from "@/lib/api/native-mailbox-scope";
import { isMissingTableError } from "@/lib/database-errors";
import { getMailboxAccessLevel } from "@/lib/mailboxes/access";
import type { SessionUser } from "@/lib/auth/types";
import { parseFollowUpDays } from "./follow-up-utils";
import { listDueFollowUps, setFollowUp, updateFollowUp } from "./service";

/** Reminders of the user that came due without a reply, optionally of one mailbox. `mailboxIds` is a native key's mailbox restriction. */
export async function listFollowUpsResponse(env: CloudflareEnv, user: Pick<SessionUser, "id" | "role">, mailboxId: string | null, mailboxIds: string[] | null = null) {
	if (mailboxId) {
		const access = isMailboxInKeyScope(mailboxIds, mailboxId) ? await getMailboxAccessLevel(getDb(env), user, mailboxId) : null;
		if (!access?.canRead) return NextResponse.json({ error: "Mailbox not found" }, { status: 404 });
	}
	return NextResponse.json({ followUps: await listDueFollowUps(env, user.id, mailboxId, mailboxIds) });
}

/** The message a reminder hangs off, when the user may read its mailbox. Reminders are personal to the user. */
export async function loadSentMessage(env: CloudflareEnv, user: Pick<SessionUser, "id" | "role">, messageId: string) {
	const db = getDb(env);
	const [message] = await db
		.select({ id: messages.id, mailboxId: messages.mailboxId, direction: messages.direction, status: messages.status })
		.from(messages)
		.where(eq(messages.id, messageId))
		.limit(1);
	const access = message?.mailboxId ? await getMailboxAccessLevel(db, user, message.mailboxId) : null;
	return message && access?.canRead ? message : null;
}

/** Arms the reminder on a sent message `body.days` from now. */
export async function armFollowUp(
	env: CloudflareEnv,
	userId: string,
	message: NonNullable<Awaited<ReturnType<typeof loadSentMessage>>>,
	body: { days?: unknown } | null,
) {
	if (message.direction !== "outbound" || message.status === "draft") {
		return NextResponse.json({ error: "Only sent messages can have a reminder" }, { status: 400 });
	}
	const days = parseFollowUpDays(body?.days);
	if (!days) return NextResponse.json({ error: "Choose a reminder delay" }, { status: 400 });
	try {
		return NextResponse.json({ followUp: await setFollowUp(env, { messageId: message.id, userId, days }) });
	} catch (error) {
		if (isMissingTableError(error)) return NextResponse.json({ error: "Apply pending database migrations first", code: "MIGRATION_REQUIRED" }, { status: 409 });
		throw error;
	}
}

/** `{ action: "dismiss" }` closes a reminder; `{ action: "snooze", days }` brings it back later. */
export async function patchFollowUp(env: CloudflareEnv, userId: string, id: string, body: { action?: unknown; days?: unknown } | null) {
	let updated: boolean;
	if (body?.action === "dismiss") {
		updated = await updateFollowUp(env, userId, id, { action: "dismiss" });
	} else if (body?.action === "snooze") {
		const days = parseFollowUpDays(body.days);
		if (!days) return NextResponse.json({ error: "Choose a reminder delay" }, { status: 400 });
		updated = await updateFollowUp(env, userId, id, { action: "snooze", days });
	} else {
		return NextResponse.json({ error: "Unknown action" }, { status: 400 });
	}
	if (!updated) return NextResponse.json({ error: "Reminder not found" }, { status: 404 });
	return NextResponse.json({ ok: true });
}

/** Whether the user's reminder `id` sits on a message in one of `mailboxIds`, for keys restricted to mailboxes. */
export async function isFollowUpInMailboxes(env: CloudflareEnv, userId: string, id: string, mailboxIds: string[]): Promise<boolean> {
	if (mailboxIds.length === 0) return false;
	try {
		const [row] = await getDb(env)
			.select({ id: followUps.id })
			.from(followUps)
			.innerJoin(messages, eq(messages.id, followUps.messageId))
			.where(and(eq(followUps.id, id), eq(followUps.userId, userId), inArray(messages.mailboxId, mailboxIds)))
			.limit(1);
		return !!row;
	} catch (error) {
		if (isMissingTableError(error)) return false;
		throw error;
	}
}
