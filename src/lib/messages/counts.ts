import { and, count, eq, inArray, sql } from "drizzle-orm";
import type { SQL } from "drizzle-orm";
import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { messages } from "@/db/schema";
import { buildMessageCounts } from "@/app/api/messages/counts/utils";
import type { SessionUser } from "@/lib/auth/types";
import { scheduledMessageCondition } from "@/lib/email/scheduled";
import { getMailboxAccessLevel, listAccessibleMailboxIds } from "@/lib/mailboxes/access";

/**
 * Folder counts behind `GET /api/messages/counts` and the native `GET /api/v1/messages/counts`.
 * `allowedMailboxIds` is an API key's mailbox restriction (null: none); a restricted key never
 * falls back to the account's own rows.
 */
export async function getMessageCounts(
	env: CloudflareEnv,
	user: Pick<SessionUser, "id" | "email" | "role">,
	mailboxId: string | null,
	allowedMailboxIds: string[] | null,
): Promise<NextResponse> {
	const db = getDb(env);
	const conditions: SQL[] = [];

	if (mailboxId) {
		if (allowedMailboxIds && !allowedMailboxIds.includes(mailboxId)) {
			return NextResponse.json({ error: "Mailbox not found" }, { status: 404 });
		}
		const access = await getMailboxAccessLevel(db, user, mailboxId);
		if (!access?.canRead) {
			return NextResponse.json({ error: "Mailbox not found" }, { status: 404 });
		}
		conditions.push(eq(messages.mailboxId, mailboxId));
	} else {
		const accessibleMailboxIds = (await listAccessibleMailboxIds(db, user)).filter((id) => !allowedMailboxIds || allowedMailboxIds.includes(id));
		if (accessibleMailboxIds.length > 0) {
			conditions.push(inArray(messages.mailboxId, accessibleMailboxIds));
		} else if (allowedMailboxIds) {
			conditions.push(sql`0 = 1`);
		} else {
			conditions.push(eq(messages.userId, user.id));
		}
	}

	const rows = await db
		.select({
			mailboxId: messages.mailboxId,
			folderId: messages.folderId,
			direction: messages.direction,
			status: messages.status,
			read: messages.read,
			starred: messages.starred,
			snoozedUntil: messages.snoozedUntil,
			total: count(),
			scheduledTotal: sql<number>`sum(case when ${scheduledMessageCondition(db)} then 1 else 0 end)`,
		})
		.from(messages)
		.where(and(...conditions))
		.groupBy(
			messages.mailboxId,
			messages.folderId,
			messages.direction,
			messages.status,
			messages.read,
			messages.starred,
			messages.snoozedUntil,
		);

	const counts = buildMessageCounts(rows);
	counts.folders.scheduled.total = rows.reduce((total, row) => total + (Number(row.scheduledTotal) || 0), 0);

	return NextResponse.json({ counts });
}
