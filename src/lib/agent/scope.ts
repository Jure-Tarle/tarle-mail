import { getDb } from "@/db";
import { listAccessibleMailboxes } from "@/lib/mailboxes/access";
import type { AgentToolContext } from "./types";

/** The mailbox id the chat takes for "all mailboxes the user can read". */
export const ALL_MAILBOXES = "all";

/**
 * Conversations across all mailboxes are stored under the user's primary mailbox (the column needs a mailbox) and
 * told apart by this id prefix, so the per-mailbox lists do not show them and they need no schema change.
 */
export const ALL_MAILBOXES_CONVERSATION_PREFIX = "convall";

export function isAllMailboxesConversation(id: string) {
	return id.startsWith(`${ALL_MAILBOXES_CONVERSATION_PREFIX}_`);
}

/**
 * Turns `mailboxId: "all"` into the readable mailboxes: `mailboxIds` and their addresses for the tools, and the
 * primary (or first) one as `mailboxId`, under which the conversation is filed. Any other context is returned as is.
 */
export async function resolveAgentScope(context: AgentToolContext): Promise<AgentToolContext> {
	if (context.mailboxId !== ALL_MAILBOXES) return context;
	const readable = await listAccessibleMailboxes(getDb(context.env), context.user);
	if (!readable.length) throw new Error("Mailbox not found");
	const anchor = readable.find((mailbox) => mailbox.isPrimary) ?? readable[0];
	return {
		...context,
		mailboxId: anchor.id,
		mailboxIds: readable.map((mailbox) => mailbox.id),
		mailboxAddresses: Object.fromEntries(readable.map((mailbox) => [mailbox.id, `${mailbox.localPart}@${mailbox.hostname}`])),
	};
}

/** Said to the model with each turn in all-mailboxes mode: which mailboxes the tools cover. */
export function allMailboxesContext(context: AgentToolContext) {
	if (!context.mailboxIds) return null;
	const list = context.mailboxIds.map((id) => `${context.mailboxAddresses?.[id] ?? id} (${id})`).join(", ");
	return `All mailboxes mode: list_emails, search_emails and email_stats cover these mailboxes together: ${list}. Each email carries its mailboxId; say which mailbox an email is in when it helps. Replies, moves and other changes act in the email's own mailbox. draft_email cannot be used here: ask the user to pick a mailbox in the chat to write a new email.`;
}
