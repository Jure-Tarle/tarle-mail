import { and, eq } from "drizzle-orm";
import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { messages } from "@/db/schema";
import { getSnoozedUntil } from "@/app/api/messages/[messageId]/snooze/utils";
import { getRescheduledAt } from "@/app/api/messages/[messageId]/reschedule/utils";
import type { SessionUser } from "@/lib/auth/types";
import { cancelScheduledSend, getScheduledTime, rescheduleScheduledSend } from "@/lib/email/scheduled";
import { enqueueOutboundJob, sendScheduledMessageNow } from "@/lib/email/send";
import { getMailboxAccessLevel } from "@/lib/mailboxes/access";

/*
 * Snooze and scheduled-send actions shared by the web routes under `/api/messages/[messageId]` and
 * the native routes under `/api/v1/messages/[messageId]`. `allowedMailboxIds` is an API key's mailbox
 * restriction (null: none); a message outside it is "not found", like one the user has no access to.
 */

type Actor = Pick<SessionUser, "id" | "role">;
type Env = CloudflareEnv;

export async function snoozeMessage(env: Env, user: Actor, messageId: string, snoozedUntilInput: unknown, allowedMailboxIds: string[] | null): Promise<NextResponse> {
	const snoozedUntil = getSnoozedUntil(snoozedUntilInput);
	if (!snoozedUntil) {
		return NextResponse.json({ error: "Choose a future snooze time" }, { status: 400 });
	}

	const db = getDb(env);
	const [message] = await db
		.select({ id: messages.id, mailboxId: messages.mailboxId, status: messages.status })
		.from(messages)
		.where(and(eq(messages.id, messageId), eq(messages.direction, "inbound")))
		.limit(1);
	if (!message?.mailboxId || message.status !== "received") {
		return NextResponse.json({ error: "Message not found" }, { status: 404 });
	}
	if (allowedMailboxIds && !allowedMailboxIds.includes(message.mailboxId)) {
		return NextResponse.json({ error: "Message not found" }, { status: 404 });
	}

	const access = await getMailboxAccessLevel(db, user, message.mailboxId);
	if (!access?.canManage) return NextResponse.json({ error: "Message not found" }, { status: 404 });

	await db
		.update(messages)
		.set({ snoozedUntil })
		.where(eq(messages.id, message.id));

	return NextResponse.json({ ok: true });
}

export async function unsnoozeMessage(env: Env, user: Actor, messageId: string, allowedMailboxIds: string[] | null): Promise<NextResponse> {
	const db = getDb(env);
	const [message] = await db
		.select({ id: messages.id, mailboxId: messages.mailboxId })
		.from(messages)
		.where(and(eq(messages.id, messageId), eq(messages.direction, "inbound")))
		.limit(1);
	if (!message?.mailboxId) return NextResponse.json({ error: "Message not found" }, { status: 404 });
	if (allowedMailboxIds && !allowedMailboxIds.includes(message.mailboxId)) {
		return NextResponse.json({ error: "Message not found" }, { status: 404 });
	}

	const access = await getMailboxAccessLevel(db, user, message.mailboxId);
	if (!access?.canManage) return NextResponse.json({ error: "Message not found" }, { status: 404 });

	await db.update(messages).set({ snoozedUntil: null }).where(eq(messages.id, message.id));
	return NextResponse.json({ ok: true });
}

/** An outbound message the actor may read and send from, or the error response to return. */
async function loadSendableMessage(env: Env, user: Actor, messageId: string, allowedMailboxIds: string[] | null, forbidden: string) {
	const db = getDb(env);
	const [message] = await db
		.select({ id: messages.id, mailboxId: messages.mailboxId, direction: messages.direction, status: messages.status })
		.from(messages)
		.where(eq(messages.id, messageId))
		.limit(1);
	if (!message?.mailboxId) return { error: NextResponse.json({ error: "Message not found" }, { status: 404 }) };
	if (allowedMailboxIds && !allowedMailboxIds.includes(message.mailboxId)) {
		return { error: NextResponse.json({ error: "Message not found" }, { status: 404 }) };
	}

	const access = await getMailboxAccessLevel(db, user, message.mailboxId);
	if (!access?.canRead) return { error: NextResponse.json({ error: "Message not found" }, { status: 404 }) };
	if (!access.canSendAs && !access.canSendOnBehalf) {
		return { error: NextResponse.json({ error: forbidden }, { status: 403 }) };
	}
	return { db, message };
}

/**
 * Moves a scheduled send to a new time. The job row is what the queue consumer
 * checks, so a queue message still holding the old time re-queues instead of
 * sending early; the fresh enqueue is what makes an earlier time take effect.
 */
export async function rescheduleMessage(env: Env, user: Actor, messageId: string, scheduledAtInput: unknown, allowedMailboxIds: string[] | null): Promise<NextResponse> {
	const scheduledAt = getRescheduledAt(scheduledAtInput);
	if (!scheduledAt) {
		return NextResponse.json({ error: "Choose a future send time" }, { status: 400 });
	}

	const loaded = await loadSendableMessage(env, user, messageId, allowedMailboxIds, "You cannot schedule sends from this mailbox");
	if (loaded.error) return loaded.error;
	const { db, message } = loaded;

	if (message.direction !== "outbound" || message.status !== "queued" || !(await getScheduledTime(db, message.id))) {
		return NextResponse.json({ error: "This message is not scheduled" }, { status: 409 });
	}
	const jobId = await rescheduleScheduledSend(db, message.id, scheduledAt);
	if (!jobId) {
		return NextResponse.json({ error: "This message is already being sent" }, { status: 409 });
	}
	await enqueueOutboundJob(env, jobId, message.id, scheduledAt);
	return NextResponse.json({ ok: true, scheduledAt: scheduledAt.toISOString() });
}

/**
 * Cancels a scheduled send and returns the message to Drafts. Deleting the job is
 * what stops delivery: the queue consumer skips messages whose job is gone.
 */
export async function cancelScheduledMessage(env: Env, user: Actor, messageId: string, allowedMailboxIds: string[] | null): Promise<NextResponse> {
	const loaded = await loadSendableMessage(env, user, messageId, allowedMailboxIds, "You cannot cancel sends from this mailbox");
	if (loaded.error) return loaded.error;
	const { db, message } = loaded;

	if (message.direction !== "outbound" || message.status !== "queued" || !(await getScheduledTime(db, message.id))) {
		return NextResponse.json({ error: "This message is not scheduled" }, { status: 409 });
	}
	if (!(await cancelScheduledSend(db, message.id))) {
		return NextResponse.json({ error: "This message is already being sent" }, { status: 409 });
	}
	return NextResponse.json({ ok: true });
}

/**
 * Sends a queued message now instead of waiting for its undo window or scheduled time.
 * The job is claimed before delivery, so the queued send cannot also deliver it.
 */
export async function sendMessageNow(env: Env, user: Actor, messageId: string, allowedMailboxIds: string[] | null): Promise<NextResponse> {
	const loaded = await loadSendableMessage(env, user, messageId, allowedMailboxIds, "You cannot send from this mailbox");
	if (loaded.error) return loaded.error;
	const { message } = loaded;

	if (message.direction !== "outbound" || message.status !== "queued") {
		return NextResponse.json({ error: "This message is already on its way" }, { status: 409 });
	}
	try {
		if (!(await sendScheduledMessageNow(env, message.id))) {
			return NextResponse.json({ error: "This message is already on its way" }, { status: 409 });
		}
	} catch (error) {
		const detail = error instanceof Error ? error.message : "Send failed";
		return NextResponse.json({ error: detail }, { status: 500 });
	}
	return NextResponse.json({ ok: true });
}
