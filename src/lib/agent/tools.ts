import { and, desc, eq, gte, inArray, isNull, lt, or } from "drizzle-orm";
import { z } from "zod";
import { scheduledMessageCondition } from "@/lib/email/scheduled";
import { getDb } from "@/db";
import { agentDraftMetadata, domains, mailboxes, messages } from "@/db/schema";
import { buildSnippet } from "@/lib/email/parse";
import { getAuthorizedSenderAddress } from "@/lib/email/sender";
import { buildReplyReferences, formatMessageIdHeader, parseMessageIdList } from "@/lib/email/threading";
import { getMailboxAccessLevel } from "@/lib/mailboxes/access";
import { buildSearchConditions } from "@/lib/search/conditions";
import { newId } from "@/lib/ids";
import { deleteMessageWithObjects } from "@/lib/email/message-cleanup";
import { listMessageAttachments } from "@/lib/email/attachments";
import { htmlToReadableText } from "@/lib/email/reply-content-utils";
import { updateMessageStatusForUser } from "@/lib/user";
import type { AgentToolContext, EmailToolName } from "./types";
import { getReplyRecipients } from "./reply";
import { formatAgentDraftBody } from "./draft-format";
import { editAgentDraft } from "./edit-draft";
import { requestAgentSend } from "./approvals/utils";
import { toolEmailSchema } from "./schema-utils";
import type { AgentDraftEditInput } from "./types";

const id = z.string().min(1).max(160);
const body = z.string().trim().min(1).max(40_000).describe("The recipient-facing email body as ordinary prose. Do not use Markdown or HTML formatting.");
const limit = z.number().int().min(1).max(50).default(20);

export const emailToolSchemas = {
	list_emails: z.object({ folder: z.enum(["inbox", "sent", "scheduled", "draft", "archived", "trash", "spam"]).default("inbox"), limit, cursor: id.nullish().describe("Omit or set to null for the first page. For subsequent pages, use only the exact nextCursor returned by list_emails for this mailbox and folder. Stop when nextCursor is null. Never invent a cursor or use a page number or offset such as '0'.") }),
	get_email: z.object({ emailId: id }),
	get_thread: z.object({ emailId: id }),
	search_emails: z.object({ query: z.string().trim().min(1).max(300), folder: z.enum(["inbox", "sent", "scheduled", "draft", "archived", "trash", "spam"]).optional(), limit }),
	draft_email: z.object({ to: toolEmailSchema, subject: z.string().trim().min(1).max(500), body }),
	draft_reply: z.object({ emailId: id, body, replyAll: z.boolean().default(false) }),
	edit_draft: z.object({
		draftId: id, expectedRevision: z.number().int().positive(),
		from: z.string().max(320).optional(), to: z.string().max(2_000).optional(),
		cc: z.string().max(2_000).nullable().optional(), bcc: z.string().max(2_000).nullable().optional(),
		subject: z.string().max(500).optional(), body: z.string().max(40_000).optional(),
		scheduledAt: z.string().max(40).nullable().optional(),
		addAttachments: z.array(z.object({ sourceEmailId: id, attachmentId: id })).max(10).optional(),
		removeAttachmentIds: z.array(id).max(10).optional(),
	}),
	review_draft_send: z.object({ draftId: id, expectedRevision: z.number().int().positive() }),
	mark_email_read: z.object({ emailId: id, read: z.boolean() }),
	move_email: z.object({ emailId: id, destination: z.enum(["inbox", "archived", "trash", "spam"]) }),
	move_emails: z.object({ emailIds: z.array(id).min(1).max(20), destination: z.enum(["inbox", "archived", "trash", "spam"]) }),
	discard_draft: z.object({ draftId: id, expectedRevision: z.number().int().positive() }),
} as const;

export const emailToolDescriptions: Record<EmailToolName, string> = {
	list_emails: "List email metadata in a mailbox folder with pagination. Omit cursor or set it to null for the first page; use the returned nextCursor for subsequent pages.",
	get_email: "Read one email and its attachment metadata without marking it read.",
	get_thread: "Read the recent conversation containing an email before drafting a reply.",
	search_emails: "Search email subject and body in this mailbox.",
	draft_email: "Save a new email draft. This never sends.",
	draft_reply: "Save a reply draft with recipients and threading derived from the source email. This never sends.",
	edit_draft: "Update a draft created by the assistant in the selected mailbox. First read it with get_email to get its current revision and attachment IDs. Can change sender, recipients, subject, body, requested schedule, and copy or remove attachments from accessible emails. Use an ISO 8601 send time with timezone offset; null clears it. This never sends or schedules delivery by itself.",
	review_draft_send: "Create a review link for the current assistant draft revision. The user must explicitly confirm before the email is sent or scheduled. This tool never sends or queues an email.",
	mark_email_read: "Mark an email as read or unread.",
	move_email: "Move an email to inbox, archive, trash, or spam.",
	move_emails: "Move up to 20 emails to inbox, archive, trash, or spam after user approval in chat.",
	discard_draft: "Discard an unedited agent draft by ID and revision.",
};

export const EMAIL_TOOL_NAMES = Object.keys(emailToolSchemas) as EmailToolName[];

function publicMessage(row: typeof messages.$inferSelect) {
	return {
		id: row.id, mailboxId: row.mailboxId, from: row.fromAddr, to: row.toAddr,
		cc: row.ccAddr, subject: row.subject, snippet: row.snippet, direction: row.direction,
		status: row.status, read: row.read, starred: row.starred, threadId: row.threadId,
		url: `/${row.status === "draft" ? "drafts" : row.status === "received" ? "inbox" : row.status}/${encodeURIComponent(row.id)}`,
		createdAt: row.createdAt,
	};
}

/** The messages the context covers: its mailbox, or in all-mailboxes mode the readable mailboxes. */
function mailboxScope(context: AgentToolContext) {
	return context.mailboxIds ? inArray(messages.mailboxId, context.mailboxIds) : eq(messages.mailboxId, context.mailboxId);
}

async function requireAccess(context: AgentToolContext, write = false, manage = false) {
	// All-mailboxes mode only reads: `mailboxIds` holds just the mailboxes the user can read. Changes run in the
	// mail's own mailbox (see runEmailTool), with that mailbox's access check.
	if (context.mailboxIds) {
		if (write || manage) throw new Error("Choose a mailbox for this");
		return null;
	}
	const access = await getMailboxAccessLevel(getDb(context.env), context.user, context.mailboxId);
	if (!access?.canRead || (write && !access.canSendOnBehalf) || (manage && !access.canManage)) {
		throw new Error("Mailbox not found or permission denied");
	}
	return access;
}

async function ownMessage(context: AgentToolContext, messageId: string, notFoundMessage = "Message not found") {
	await requireAccess(context);
	const [row] = await getDb(context.env).select().from(messages).where(and(eq(messages.id, messageId), mailboxScope(context))).limit(1);
	if (!row || (row.status === "draft" && row.userId !== context.user.id)) throw new Error(notFoundMessage);
	return row;
}

async function createDraft(context: AgentToolContext, input: { to: string; cc?: string; subject: string; body: string; source?: typeof messages.$inferSelect }) {
	await requireAccess(context, true);
	const formattedBody = formatAgentDraftBody(input.body);
	if (!formattedBody.text) throw new Error("Draft body is empty");
	const db = getDb(context.env);
	const [mailbox] = await db.select({ localPart: mailboxes.localPart, hostname: domains.hostname }).from(mailboxes).innerJoin(domains, eq(mailboxes.domainId, domains.id)).where(eq(mailboxes.id, context.mailboxId)).limit(1);
	if (!mailbox) throw new Error("Mailbox not found");
	const sender = await getAuthorizedSenderAddress(context.env, { userId: context.user.id, mailboxId: context.mailboxId, from: `${mailbox.localPart}@${mailbox.hostname}` });
	const source = input.source;
	const references = source ? buildReplyReferences(parseMessageIdList(source.references), source.providerMessageId) : [];
	const draftId = newId("msg");
	await db.insert(messages).values({
		id: draftId, userId: context.user.id, mailboxId: context.mailboxId,
		direction: "outbound", fromAddr: sender.fromAddr, toAddr: input.to, ccAddr: input.cc || null,
		subject: input.subject, textBody: formattedBody.text, htmlBody: formattedBody.html, snippet: buildSnippet(formattedBody.text, null),
		status: "draft", read: true, inReplyTo: source?.providerMessageId ?? null,
		references: references.length ? formatMessageIdHeader(references) : null,
		threadId: source?.threadId ?? null,
	});
	try {
		await db.insert(agentDraftMetadata).values({ draftId, mailboxId: context.mailboxId, origin: context.origin, sourceMessageId: source?.id ?? null });
	} catch (error) {
		await db.delete(messages).where(eq(messages.id, draftId));
		throw error;
	}
	return { draftId, revision: 1, sourceMessageId: source?.id ?? null, status: "draft_created", composerUrl: `/drafts/${draftId}` };
}

/** All-mailboxes mode: a tool about given emails runs in the mailbox those emails are in. */
async function inOwnMailbox(context: AgentToolContext, name: EmailToolName, input: Record<string, unknown>): Promise<AgentToolContext> {
	if (name === "draft_email") throw new Error("Writing a new email needs one mailbox: ask the user to pick it in the chat");
	const ids = name === "move_emails" ? [...new Set(input.emailIds as string[])] : [(input.emailId ?? input.draftId) as string];
	const rows = await getDb(context.env).select({ mailboxId: messages.mailboxId }).from(messages).where(and(inArray(messages.id, ids), mailboxScope(context)));
	const mailboxIds = [...new Set(rows.map((row) => row.mailboxId).filter((id): id is string => !!id))];
	if (rows.length !== ids.length || !mailboxIds.length) throw new Error("Message not found");
	if (mailboxIds.length > 1) throw new Error("These emails are in different mailboxes: move the emails of one mailbox at a time");
	return { ...context, mailboxId: mailboxIds[0], mailboxIds: undefined, mailboxAddresses: undefined };
}

export async function runEmailTool(context: AgentToolContext, name: EmailToolName, rawInput: unknown): Promise<unknown> {
	const input = emailToolSchemas[name].parse(rawInput) as Record<string, unknown>;
	if (context.mailboxIds && name !== "list_emails" && name !== "search_emails") {
		return runEmailTool(await inOwnMailbox(context, name, input), name, input);
	}
	const db = getDb(context.env);
	if (name === "list_emails" || name === "search_emails") {
		await requireAccess(context);
		const folder = (name === "list_emails" ? input.folder : input.folder) as string | undefined;
		const conditions = [mailboxScope(context)];
		if (folder === "draft") conditions.push(eq(messages.status, "draft"), eq(messages.userId, context.user.id));
		else if (folder === "sent") conditions.push(eq(messages.status, "sent"));
		else if (folder === "scheduled") conditions.push(scheduledMessageCondition(db));
		else if (folder === "inbox") conditions.push(eq(messages.status, "received"), isNull(messages.folderId));
		else if (folder === "archived" || folder === "trash" || folder === "spam") conditions.push(eq(messages.status, folder));
		else conditions.push(or(eq(messages.userId, context.user.id), eq(messages.direction, "inbound"))!);
		if (name === "search_emails") conditions.push(...buildSearchConditions(input.query as string, context.timeZone));
		if (input.cursor) {
			const cursor = await ownMessage(context, input.cursor as string, "Invalid pagination cursor. To start from the first page, omit cursor or set it to null. For subsequent pages, use only the nextCursor returned by list_emails for this mailbox and folder; never invent a cursor or use a page number or offset.");
			conditions.push(lt(messages.createdAt, cursor.createdAt));
		}
		const pageSize = input.limit as number;
		const rows = await db.select().from(messages).where(and(...conditions)).orderBy(desc(messages.createdAt)).limit(pageSize + 1);
		return { emails: rows.slice(0, pageSize).map(publicMessage), nextCursor: rows.length > pageSize ? rows[pageSize - 1]?.id : null };
	}
	if (name === "get_email") {
		const row = await ownMessage(context, input.emailId as string);
		const attachments = await listMessageAttachments(context.env, row.id);
		const text = (row.textBody || htmlToReadableText(row.htmlBody)).slice(0, 30_000);
		const [metadata] = row.status === "draft" ? await db.select({ revision: agentDraftMetadata.revision, scheduledAt: agentDraftMetadata.scheduledAt }).from(agentDraftMetadata).where(eq(agentDraftMetadata.draftId, row.id)).limit(1) : [];
		return { ...publicMessage(row), ...(row.status === "draft" ? { bcc: row.bccAddr, revision: metadata?.revision ?? null, scheduledAt: metadata?.scheduledAt?.toISOString() ?? null } : {}), text, truncated: (row.textBody || row.htmlBody || "").length > 30_000, attachments: attachments.map(({ id, filename, size, type }) => ({ id, filename, size, contentType: type })) };
	}
	if (name === "get_thread") {
		const anchor = await ownMessage(context, input.emailId as string);
		const rows = anchor.threadId
			? await db.select().from(messages).where(and(eq(messages.mailboxId, context.mailboxId), eq(messages.threadId, anchor.threadId))).orderBy(desc(messages.createdAt)).limit(21)
			: [anchor];
		return { emails: rows.slice(0, 20).reverse().filter((row) => row.status === "draft" ? row.userId === context.user.id : (row.status !== "spam" && row.status !== "trash") || row.id === anchor.id).map((row) => ({ ...publicMessage(row), text: (row.textBody || htmlToReadableText(row.htmlBody)).slice(0, 5_000) })), truncated: rows.length > 20 };
	}
	if (name === "draft_email") return createDraft(context, { to: input.to as string, subject: input.subject as string, body: input.body as string });
	if (name === "draft_reply") {
		const source = await ownMessage(context, input.emailId as string);
		if (source.direction !== "inbound" || source.status === "spam" || source.status === "trash") throw new Error("Cannot reply to this message");
		const recipients = await getReplyRecipients(context, source, input.replyAll as boolean);
		const subject = /^re\s*(\[\d+\])?\s*:/i.test(source.subject ?? "") ? source.subject! : `Re: ${source.subject ?? ""}`;
		return createDraft(context, { ...recipients, subject, body: input.body as string, source });
	}
	if (name === "edit_draft") return editAgentDraft(context, input as unknown as AgentDraftEditInput);
	if (name === "review_draft_send") {
		if (context.origin !== "chat") throw new Error("Open the draft in Tarle Mail to review delivery");
		const draft = await ownMessage(context, input.draftId as string);
		if (draft.status !== "draft") throw new Error("Draft not found in the selected mailbox");
		const result = await requestAgentSend(context.env, context.user, input.draftId as string, input.expectedRevision as number);
		return { draftId: input.draftId, revision: input.expectedRevision, status: "pending_approval", scheduledAt: result.snapshot.scheduledAt, reviewUrl: result.reviewUrl };
	}
	if (name === "mark_email_read") {
		const row = await ownMessage(context, input.emailId as string);
		if (context.origin === "chat") return { action: name, status: "pending_approval", emailId: row.id, read: input.read, emails: [publicMessage(row)] };
		await db.update(messages).set({ read: input.read as boolean }).where(eq(messages.id, row.id));
		return { emailId: row.id, read: input.read };
	}
	if (name === "move_email" || name === "move_emails") {
		await requireAccess(context, false, true);
		const ids = name === "move_email" ? [input.emailId as string] : [...new Set(input.emailIds as string[])];
		const rows = await Promise.all(ids.map((messageId) => ownMessage(context, messageId)));
		if (rows.some((row) => row.status === "draft" || row.status === "sent")) throw new Error("Cannot move this message");
		const destination = input.destination as string;
		if (context.origin === "chat") return { action: name, status: "pending_approval", emailIds: ids, destination, emails: rows.map(publicMessage) };
		for (const row of rows) {
			const moved = await updateMessageStatusForUser(context.env, context.user, row.id, destination === "inbox" ? "received" : destination);
			if (!moved) throw new Error("Message could not be moved");
		}
		return { emailIds: ids, destination, status: "approved" };
	}
	if (name === "discard_draft") {
		const row = await ownMessage(context, input.draftId as string);
		const [metadata] = await db.select().from(agentDraftMetadata).where(eq(agentDraftMetadata.draftId, row.id)).limit(1);
		if (row.status !== "draft" || !metadata || metadata.revision !== input.expectedRevision || metadata.humanEditedAt) throw new Error("Draft changed or cannot be discarded");
		if (context.origin === "chat") return { action: name, status: "pending_approval", draftId: row.id, expectedRevision: input.expectedRevision, emails: [publicMessage(row)] };
		await deleteMessageWithObjects(context.env, db, row.id, row.rawR2Key);
		return { draftId: row.id, status: "discarded" };
	}
	throw new Error("Unknown tool");
}

/** Chat-only: counts for charts, computed in the database instead of from paged email lists. */
export const emailStatsSchema = z.object({
	folder: z.enum(["inbox", "sent", "archived", "spam", "all"]).default("inbox"),
	days: z.number().int().min(1).max(90).default(7).describe("How many days back from today, in the user's timezone"),
	groupBy: z.enum(["sender", "day", "mailbox"]).describe("sender: the senders with most emails; day: emails per day; mailbox: emails per mailbox (useful in all mailboxes mode)"),
	top: z.number().int().min(1).max(15).default(8).describe("With groupBy sender: how many senders to list; the rest is summed as other"),
});

const STATS_ROW_LIMIT = 5_000;

export async function runEmailStats(context: AgentToolContext, rawInput: unknown) {
	const input = emailStatsSchema.parse(rawInput);
	await requireAccess(context);
	const zone = context.timeZone || "UTC";
	const dayKey = (date: Date) => new Intl.DateTimeFormat("en-CA", { timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit" }).format(date);
	const since = new Date(Date.now() - input.days * 86_400_000);
	const conditions = [mailboxScope(context), gte(messages.createdAt, since)];
	if (input.folder === "inbox") conditions.push(eq(messages.status, "received"), isNull(messages.folderId));
	else if (input.folder === "sent") conditions.push(eq(messages.status, "sent"));
	else if (input.folder === "archived" || input.folder === "spam") conditions.push(eq(messages.status, input.folder));
	else conditions.push(or(eq(messages.status, "received"), eq(messages.status, "sent"), eq(messages.status, "archived"))!);
	const rows = await getDb(context.env).select({ fromAddr: messages.fromAddr, createdAt: messages.createdAt, mailboxId: messages.mailboxId }).from(messages).where(and(...conditions)).orderBy(desc(messages.createdAt)).limit(STATS_ROW_LIMIT);
	const truncated = rows.length === STATS_ROW_LIMIT;
	if (input.groupBy === "day") {
		const counts = new Map<string, number>();
		for (let offset = input.days - 1; offset >= 0; offset--) counts.set(dayKey(new Date(Date.now() - offset * 86_400_000)), 0);
		for (const row of rows) { const key = dayKey(row.createdAt); if (counts.has(key)) counts.set(key, (counts.get(key) ?? 0) + 1); }
		return { folder: input.folder, timeZone: zone, days: [...counts].map(([date, count]) => ({ date, count })), total: rows.length, truncated };
	}
	if (input.groupBy === "mailbox") {
		const perMailbox = new Map<string, number>();
		for (const row of rows) if (row.mailboxId) perMailbox.set(row.mailboxId, (perMailbox.get(row.mailboxId) ?? 0) + 1);
		const mailboxes = [...perMailbox].map(([id, count]) => ({ mailbox: context.mailboxAddresses?.[id] ?? id, count })).sort((a, b) => b.count - a.count);
		return { folder: input.folder, days: input.days, mailboxes, total: rows.length, truncated };
	}
	const counts = new Map<string, { sender: string; count: number }>();
	for (const row of rows) {
		const address = (/<([^>]+)>/.exec(row.fromAddr)?.[1] ?? row.fromAddr).trim().toLowerCase();
		const entry = counts.get(address) ?? { sender: address, count: 0 };
		entry.count += 1;
		counts.set(address, entry);
	}
	const sorted = [...counts.values()].sort((a, b) => b.count - a.count);
	const top = sorted.slice(0, input.top);
	const other = sorted.slice(input.top).reduce((sum, entry) => sum + entry.count, 0);
	return { folder: input.folder, days: input.days, senders: top, other, total: rows.length, truncated };
}
