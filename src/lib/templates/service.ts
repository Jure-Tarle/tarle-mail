import { and, desc, eq, inArray } from "drizzle-orm";
import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { messages } from "@/db/schema";
import { isMailboxInKeyScope } from "@/lib/api/native-mailbox-scope";
import { newId } from "@/lib/ids";
import { buildSnippet } from "@/lib/email/parse";
import { deleteMessageWithObjects } from "@/lib/email/message-cleanup";
import { getAuthorizedSenderAddress } from "@/lib/email/sender";

export type TemplateInput = { mailboxId?: string | null; from?: string; title?: string; html?: string; text?: string };

const TITLE_MAX = 200;

/**
 * Templates are outbound messages with status "template": they look like drafts in the database but
 * no draft, folder or count query ever selects them. `mailboxIds` is a native key's mailbox
 * restriction (null: none).
 */
export async function listTemplates(env: CloudflareEnv, userId: string, mailboxIds: string[] | null = null) {
	if (mailboxIds && mailboxIds.length === 0) return [];
	return getDb(env)
		.select({ id: messages.id, subject: messages.subject, htmlBody: messages.htmlBody, textBody: messages.textBody })
		.from(messages)
		.where(and(eq(messages.userId, userId), eq(messages.status, "template"), ...(mailboxIds ? [inArray(messages.mailboxId, mailboxIds)] : [])))
		.orderBy(desc(messages.createdAt))
		.limit(200);
}

export async function createTemplate(env: CloudflareEnv, userId: string, input: TemplateInput | null, mailboxIds: string[] | null = null) {
	const title = input?.title?.trim().slice(0, TITLE_MAX);
	const html = input?.html ?? "";
	const text = input?.text ?? "";
	if (!title || !(html.trim() || text.trim())) return NextResponse.json({ error: "Enter a title and content." }, { status: 400 });
	let sender: Awaited<ReturnType<typeof getAuthorizedSenderAddress>>;
	try {
		sender = await getAuthorizedSenderAddress(env, { userId, from: input?.from ?? "", mailboxId: input?.mailboxId });
	} catch (error) {
		return NextResponse.json({ error: error instanceof Error ? error.message : "Mailbox is not authorized" }, { status: 403 });
	}
	if (!isMailboxInKeyScope(mailboxIds, sender.mailboxId)) return NextResponse.json({ error: "Mailbox is not authorized" }, { status: 403 });
	const id = newId("msg");
	await getDb(env).insert(messages).values({
		id,
		userId,
		mailboxId: sender.mailboxId,
		direction: "outbound",
		fromAddr: sender.fromAddr,
		toAddr: "",
		subject: title,
		snippet: buildSnippet(text || null, html || null),
		textBody: text || null,
		htmlBody: html || null,
		status: "template",
		read: true,
	});
	return NextResponse.json({ template: { id, subject: title, htmlBody: html || null, textBody: text || null } }, { status: 201 });
}

async function findTemplate(env: CloudflareEnv, userId: string, id: string, mailboxIds: string[] | null) {
	const [row] = await getDb(env)
		.select({ id: messages.id, rawR2Key: messages.rawR2Key, subject: messages.subject, htmlBody: messages.htmlBody, textBody: messages.textBody, mailboxId: messages.mailboxId })
		.from(messages)
		.where(and(eq(messages.id, id), eq(messages.userId, userId), eq(messages.status, "template")))
		.limit(1);
	return row && isMailboxInKeyScope(mailboxIds, row.mailboxId) ? row : null;
}

export async function deleteTemplate(env: CloudflareEnv, userId: string, id: string, mailboxIds: string[] | null = null) {
	const row = await findTemplate(env, userId, id, mailboxIds);
	if (!row) return NextResponse.json({ error: "Template not found" }, { status: 404 });
	await deleteMessageWithObjects(env, getDb(env), row.id, row.rawR2Key);
	return NextResponse.json({ ok: true });
}

/** Changes the given parts of a template; a template keeps a title and some content, as on creation. */
export async function updateTemplate(env: CloudflareEnv, userId: string, id: string, input: Pick<TemplateInput, "title" | "html" | "text"> | null, mailboxIds: string[] | null = null) {
	const row = await findTemplate(env, userId, id, mailboxIds);
	if (!row) return NextResponse.json({ error: "Template not found" }, { status: 404 });
	const title = (input?.title ?? row.subject ?? "").trim().slice(0, TITLE_MAX);
	const html = input?.html ?? row.htmlBody ?? "";
	const text = input?.text ?? row.textBody ?? "";
	if (!title || !(html.trim() || text.trim())) return NextResponse.json({ error: "Enter a title and content." }, { status: 400 });
	await getDb(env)
		.update(messages)
		.set({ subject: title, snippet: buildSnippet(text || null, html || null), textBody: text || null, htmlBody: html || null })
		.where(eq(messages.id, row.id));
	return NextResponse.json({ template: { id: row.id, subject: title, htmlBody: html || null, textBody: text || null } });
}
