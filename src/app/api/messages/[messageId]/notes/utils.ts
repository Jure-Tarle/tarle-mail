import { NextResponse } from "next/server";
import { getDb } from "@/db";
import type { AppDatabase } from "@/db";
import { getCurrentUser } from "@/lib/auth/cookies";
import type { SessionUser } from "@/lib/auth/types";
import { getEnv } from "@/lib/cloudflare";
import { conversationForUser } from "@/lib/notes/service";
import type { NoteConversation } from "@/lib/notes/types";

export type LoadedNoteConversation = {
	user: SessionUser;
	db: AppDatabase;
	conversation: NoteConversation;
};

/** The signed-in user and the conversation of `messageId`, when they may read its mailbox. */
export async function loadNoteConversation(request: Request, messageId: string): Promise<LoadedNoteConversation | { error: NextResponse }> {
	const env = getEnv();
	const user = await getCurrentUser(env, request);
	if (!user) return { error: NextResponse.json({ error: "Unauthorized" }, { status: 401 }) };
	const db = getDb(env);
	const conversation = await conversationForUser(db, user, messageId);
	if (!conversation) return { error: NextResponse.json({ error: "Message not found" }, { status: 404 }) };
	return { user, db, conversation };
}
