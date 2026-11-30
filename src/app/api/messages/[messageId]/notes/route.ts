import { addNoteResponse, listNotesResponse } from "@/lib/notes/actions";
import { loadNoteConversation } from "./utils";

type RouteContext = { params: Promise<{ messageId: string }> };

export async function GET(request: Request, context: RouteContext) {
	const loaded = await loadNoteConversation(request, (await context.params).messageId);
	if ("error" in loaded) return loaded.error;
	return listNotesResponse(loaded.db, loaded.conversation, loaded.user.id);
}

export async function POST(request: Request, context: RouteContext) {
	const loaded = await loadNoteConversation(request, (await context.params).messageId);
	if ("error" in loaded) return loaded.error;
	return addNoteResponse(request, loaded.db, loaded.conversation, loaded.user.id);
}
