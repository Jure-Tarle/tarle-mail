import { eq } from "drizzle-orm";
import { NextResponse } from "next/server";
import type { AppDatabase } from "@/db";
import { messages } from "@/db/schema";

/** Whether a key limited to `mailboxIds` (null: no limit) may touch `mailboxId`. */
export function isMailboxInKeyScope(mailboxIds: string[] | null, mailboxId: string | null | undefined): boolean {
	return !mailboxIds || (!!mailboxId && mailboxIds.includes(mailboxId));
}

/**
 * A 404 for a message outside the key's mailbox restriction, or null to carry on. The web access
 * check still runs afterwards; this only narrows what a restricted key can reach. A missing message
 * and one in another mailbox look the same, like a foreign message does on the web routes.
 */
export async function messageOutsideKeyScope(db: AppDatabase, mailboxIds: string[] | null, messageId: string): Promise<NextResponse | null> {
	if (!mailboxIds) return null;
	const [message] = await db.select({ mailboxId: messages.mailboxId }).from(messages).where(eq(messages.id, messageId)).limit(1);
	return isMailboxInKeyScope(mailboxIds, message?.mailboxId) ? null : NextResponse.json({ error: "Message not found" }, { status: 404 });
}
