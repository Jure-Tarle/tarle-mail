import { eq } from "drizzle-orm";
import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { messages } from "@/db/schema";
import { isMailboxInKeyScope } from "@/lib/api/native-mailbox-scope";
import type { SessionUser } from "@/lib/auth/types";
import { isMissingTableError } from "@/lib/database-errors";
import { getMailboxAccessLevel } from "@/lib/mailboxes/access";
import { getMessageTrackingSummary } from "./open-tracking";

/** Who opened a sent message, when tracking was on. `mailboxIds` is a native key's mailbox restriction. */
export async function getMessageOpens(env: CloudflareEnv, user: Pick<SessionUser, "id" | "role">, messageId: string, mailboxIds: string[] | null = null) {
	const db = getDb(env);
	const [message] = await db
		.select({ mailboxId: messages.mailboxId, direction: messages.direction })
		.from(messages)
		.where(eq(messages.id, messageId))
		.limit(1);
	if (!message?.mailboxId || !isMailboxInKeyScope(mailboxIds, message.mailboxId)) return NextResponse.json({ error: "Message not found" }, { status: 404 });
	const access = await getMailboxAccessLevel(db, user, message.mailboxId);
	if (!access?.canRead) return NextResponse.json({ error: "Message not found" }, { status: 404 });
	if (message.direction !== "outbound") return NextResponse.json({ tracking: null });

	try {
		return NextResponse.json({ tracking: await getMessageTrackingSummary(env, messageId) });
	} catch (error) {
		if (isMissingTableError(error)) return NextResponse.json({ tracking: null });
		throw error;
	}
}
