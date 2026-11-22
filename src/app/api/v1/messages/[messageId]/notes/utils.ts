import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { isMailboxInKeyScope } from "@/lib/api/native-mailbox-scope";
import { getEnv } from "@/lib/cloudflare";
import { conversationForUser } from "@/lib/notes/service";

/** The key's user and the conversation of `messageId`, when the user and the key may read its mailbox. */
export async function loadNativeNoteConversation(request: Request, messageId: string) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return { error: auth };
	const db = getDb(env);
	const conversation = await conversationForUser(db, auth.user, messageId);
	if (!conversation || !isMailboxInKeyScope(auth.mailboxIds, conversation.mailboxId)) {
		return { error: NextResponse.json({ error: "Message not found" }, { status: 404 }) };
	}
	return { user: auth.user, db, conversation };
}
