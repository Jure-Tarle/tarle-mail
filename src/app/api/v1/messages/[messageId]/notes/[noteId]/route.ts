import { deleteNoteResponse, updateNoteResponse } from "@/lib/notes/actions";
import { loadNativeNoteConversation } from "../utils";

type RouteContext = { params: Promise<{ messageId: string; noteId: string }> };

export async function PATCH(request: Request, context: RouteContext) {
	const { messageId, noteId } = await context.params;
	const loaded = await loadNativeNoteConversation(request, messageId);
	if ("error" in loaded) return loaded.error;
	return updateNoteResponse(request, loaded.db, loaded.conversation, loaded.user.id, noteId);
}

export async function DELETE(request: Request, context: RouteContext) {
	const { messageId, noteId } = await context.params;
	const loaded = await loadNativeNoteConversation(request, messageId);
	if ("error" in loaded) return loaded.error;
	return deleteNoteResponse(loaded.db, loaded.conversation, loaded.user.id, noteId);
}
