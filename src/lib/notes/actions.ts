import { NextResponse } from "next/server";
import type { AppDatabase } from "@/db";
import { isMissingTableError } from "@/lib/database-errors";
import { addConversationNote, CONVERSATION_NOTE_MAX_LENGTH, deleteConversationNote, listConversationNotes, updateConversationNote } from "./service";
import type { NoteConversation } from "./types";

const migrationRequired = () => NextResponse.json({ error: "Apply pending database migrations first", code: "MIGRATION_REQUIRED" }, { status: 409 });

function noteChangeError(error: "not_found" | "forbidden") {
	return error === "forbidden"
		? NextResponse.json({ error: "You cannot change this note" }, { status: 403 })
		: NextResponse.json({ error: "Note not found" }, { status: 404 });
}

/** The trimmed `html` of a request body, or the response to send when it is missing or too long. */
async function readNoteHtml(request: Request): Promise<{ html: string; attachToMessage: boolean } | { error: NextResponse }> {
	const body = (await request.json().catch(() => null)) as { html?: unknown; attachToMessage?: unknown } | null;
	const html = typeof body?.html === "string" ? body.html.trim() : "";
	if (!html) return { error: NextResponse.json({ error: "Note is empty" }, { status: 400 }) };
	if (html.length > CONVERSATION_NOTE_MAX_LENGTH) return { error: NextResponse.json({ error: "Note is too long" }, { status: 400 }) };
	return { html, attachToMessage: body?.attachToMessage === true };
}

export async function listNotesResponse(db: AppDatabase, conversation: NoteConversation, userId: string) {
	try {
		return NextResponse.json({ notes: await listConversationNotes(db, conversation, userId) });
	} catch (error) {
		if (isMissingTableError(error)) return NextResponse.json({ notes: [] });
		throw error;
	}
}

/** Adds a note; `attachToMessage: true` makes it about this email rather than the whole conversation. */
export async function addNoteResponse(request: Request, db: AppDatabase, conversation: NoteConversation, userId: string) {
	const input = await readNoteHtml(request);
	if ("error" in input) return input.error;
	try {
		const note = await addConversationNote(db, conversation, userId, input);
		return NextResponse.json({ note }, { status: 201 });
	} catch (error) {
		if (isMissingTableError(error)) return migrationRequired();
		throw error;
	}
}

/** Replaces the text of the caller's own note. */
export async function updateNoteResponse(request: Request, db: AppDatabase, conversation: NoteConversation, userId: string, noteId: string) {
	const input = await readNoteHtml(request);
	if ("error" in input) return input.error;
	try {
		const result = await updateConversationNote(db, conversation, userId, noteId, input.html);
		return result.ok ? NextResponse.json({ note: result.note }) : noteChangeError(result.error);
	} catch (error) {
		if (isMissingTableError(error)) return migrationRequired();
		throw error;
	}
}

export async function deleteNoteResponse(db: AppDatabase, conversation: NoteConversation, userId: string, noteId: string) {
	try {
		const result = await deleteConversationNote(db, conversation, userId, noteId);
		return result.ok ? NextResponse.json({ ok: true }) : noteChangeError(result.error);
	} catch (error) {
		if (isMissingTableError(error)) return migrationRequired();
		throw error;
	}
}
