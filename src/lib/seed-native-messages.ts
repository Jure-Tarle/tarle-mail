import { buildSnippet } from "@/lib/email/parse";
import { estimateMessageSize } from "@/lib/mailboxes/storage-limits";
import type { messageAttachments, messages } from "@/db/schema";

/** Every fixture row id starts with this, which is how a reset finds exactly what the seed created. */
export const NATIVE_FIXTURE_PREFIX = "nfx-";

export const BULK_MESSAGE_COUNT = 500;
const THREAD_COUNT = 40;
const MINUTES_BETWEEN_MESSAGES = 41;

type MessageInsert = typeof messages.$inferInsert;
type AttachmentInsert = typeof messageAttachments.$inferInsert;

export type SeedAttachment = { row: AttachmentInsert; content: Uint8Array };
export type BulkMessages = {
	rows: MessageInsert[];
	attachments: SeedAttachment[];
	/** Distinct "Name <address>" strings that wrote or received mail, for the contact list. */
	correspondents: string[];
};

const correspondents = [
	["Maya Chen", "maya@acme.test"],
	["Northwind DevOps", "devops@northwind.test"],
	["Contoso Finance", "finance@contoso.test"],
	["Lumen Recruiting", "jobs@lumenhq.test"],
	["Globex Procurement", "procurement@globex.test"],
	["Initech Ops", "ops@initech.test"],
	["Umbrella AP", "ap@umbrella.test"],
	["Cobalt Support", "support@cobalt.test"],
	["Stark Newsletter", "news@stark.test"],
	["Wayne Travel", "booking@wayne.test"],
	["Hooli Billing", "billing@hooli.test"],
	["Pied Piper", "team@piedpiper.test"],
].map(([name, address]) => `"${name}" <${address}>`);

const subjects = [
	"Quarterly planning",
	"Invoice for October",
	"Webhook retries",
	"Interview schedule",
	"Purchase order 4821",
	"Server maintenance window",
	"Travel itinerary",
	"Contract renewal",
	"Design review notes",
	"Onboarding checklist",
	"Security advisory",
	"Team offsite",
	"Budget approval",
	"Release candidate feedback",
	"Support escalation",
	"Meeting minutes",
	"Shipping confirmation",
	"Password policy update",
	"Customer survey results",
	"Holiday coverage",
];

const paragraphs = [
	"Thanks for the update. I looked at the numbers again and the totals match what we agreed last week.",
	"Could you confirm the timeline before Friday? The team needs the date to schedule the follow-up work.",
	"I attached the latest draft. Please mark anything that needs another pass and send it back.",
	"Short note from my side: nothing blocks us right now, but the open question from Monday is still unanswered.",
	"We moved the review to the afternoon. The agenda is unchanged, and the notes will go out the same day.",
];

// A 1x1 PNG, a one-page PDF skeleton, and two text files: small enough to store, distinct enough to tell apart.
const PNG_BASE64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==";
const PDF_TEXT = "%PDF-1.1\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n";
const encoder = new TextEncoder();
const attachmentKinds = [
	{ filename: "report.pdf", contentType: "application/pdf", content: encoder.encode(PDF_TEXT) },
	{ filename: "photo.png", contentType: "image/png", content: Uint8Array.from(atob(PNG_BASE64), (char) => char.charCodeAt(0)) },
	{ filename: "notes.txt", contentType: "text/plain", content: encoder.encode("Meeting notes\n- item one\n- item two\n") },
	{ filename: "data.csv", contentType: "text/csv", content: encoder.encode("id,name,total\n1,Alpha,10\n2,Beta,20\n") },
];

export function fixtureAttachment(filename: string): Uint8Array {
	return attachmentKinds.find((kind) => kind.filename === filename)!.content;
}

export function attachmentR2Key(messageId: string, filename: string): string {
	return `seed-native/${messageId}/${filename}`;
}

function pad(value: number, width = 4): string {
	return String(value + 1).padStart(width, "0");
}

type BodyKind = "text" | "html" | "html-remote";

/**
 * "html-remote" carries a remote banner, a remote link and a 1x1 tracking pixel, so the reader's remote
 * content handling has something to block. "html" is self-contained markup.
 */
function buildBodies(kind: BodyKind, n: number, paragraph: string, subject: string) {
	if (kind === "text") return { text: paragraph, html: null };
	const banner = kind === "html-remote" ? `<img src="https://images.native.test/banner-${n}.jpg" alt="Banner" width="600">` : "";
	const link = kind === "html-remote" ? `<p><a href="https://links.native.test/c/${n}">Open in browser</a></p>` : "";
	const pixel = kind === "html-remote" ? `<img src="https://track.native.test/o/nfx-${n}.gif" width="1" height="1" alt="" style="display:none">` : "";
	const html = `<html><body><h1>${subject}</h1>${banner}<p>${paragraph}</p><ul><li>First point</li><li>Second point</li></ul>${link}${pixel}</body></html>`;
	return { text: paragraph, html };
}

/**
 * The 500 messages of the bulk mailbox: a deterministic mix of plain text, HTML (with and without remote
 * images and a tracking pixel), attachments, 40 threads of 3 to 5 messages, starred and unread mail, mail
 * in custom folders, and a few drafts, spam and trash. One inbox message is snoozed.
 */
export function buildBulkMessages(input: {
	now: number;
	userId: string;
	mailboxId: string;
	address: string;
	folderIds: string[];
}): BulkMessages {
	const { now, userId, mailboxId, address, folderIds } = input;
	const mine = `"Native User" <${address}>`;
	const rows: MessageInsert[] = [];
	const attachments: SeedAttachment[] = [];
	const standalone: number[] = [];
	let threadNumber = 0;
	let n = 0;

	const add = (options: {
		who: string;
		subject: string;
		inbound: boolean;
		status: string;
		folderId: string | null;
		threadId?: string;
		inReplyTo?: string;
		references?: string;
	}) => {
		const id = `${NATIVE_FIXTURE_PREFIX}msg-${pad(n)}`;
		const providerMessageId = `<${id}@native.test>`;
		const kind: BodyKind = options.status === "draft" ? "text" : n % 5 === 0 ? "html-remote" : n % 5 === 1 ? "html" : "text";
		const bodies = buildBodies(kind, n, paragraphs[n % paragraphs.length], options.subject);
		const attachmentCount = n % 37 === 0 ? 2 : n % 13 === 0 ? 1 : 0;
		const stored = Array.from({ length: attachmentCount }, (_, index) => {
			const kindIndex = (n + index) % attachmentKinds.length;
			const { filename, contentType, content } = attachmentKinds[kindIndex];
			return {
				row: { id: `${NATIVE_FIXTURE_PREFIX}att-${pad(n)}-${index + 1}`, messageId: id, filename, contentType, size: content.byteLength, disposition: "attachment" as const, r2Key: attachmentR2Key(id, filename) },
				content,
			};
		});
		attachments.push(...stored);
		rows.push({
			id,
			userId,
			mailboxId,
			direction: options.inbound ? "inbound" : "outbound",
			providerMessageId,
			folderId: options.folderId,
			fromAddr: options.inbound ? options.who : mine,
			toAddr: options.inbound ? mine : options.who,
			subject: options.subject,
			snippet: buildSnippet(bodies.text, bodies.html),
			textBody: bodies.text,
			htmlBody: bodies.html,
			sizeBytes: estimateMessageSize({ subject: options.subject, text: bodies.text, html: bodies.html, attachmentBytes: stored.reduce((total, item) => total + item.content.byteLength, 0) }),
			status: options.status,
			read: !options.inbound || n % 3 !== 0,
			starred: n % 7 === 0,
			threadId: options.threadId ?? providerMessageId,
			inReplyTo: options.inReplyTo ?? null,
			references: options.references ?? null,
			hasUnsubscribe: kind === "html-remote" && n % 10 === 0,
			createdAt: new Date(now - (BULK_MESSAGE_COUNT - n) * MINUTES_BETWEEN_MESSAGES * 60_000),
		});
		n += 1;
		return providerMessageId;
	};

	while (n < BULK_MESSAGE_COUNT) {
		const size = 3 + (threadNumber % 3);
		if (threadNumber < THREAD_COUNT && n % 12 === 0 && n + size <= BULK_MESSAGE_COUNT) {
			const who = correspondents[threadNumber % correspondents.length];
			const topic = subjects[(threadNumber * 7) % subjects.length];
			const folderId = threadNumber % 4 === 0 ? folderIds[threadNumber % folderIds.length] : null;
			const chain: string[] = [];
			for (let position = 0; position < size; position += 1) {
				const inbound = position % 2 === 0;
				const providerMessageId = add({
					who,
					subject: position === 0 ? topic : `Re: ${topic}`,
					inbound,
					status: inbound ? "received" : "sent",
					folderId: inbound ? folderId : null,
					threadId: chain[0],
					inReplyTo: chain[chain.length - 1],
					references: chain.length ? chain.join(" ") : undefined,
				});
				chain.push(providerMessageId);
			}
			threadNumber += 1;
			continue;
		}
		const inbound = !(n % 97 === 0 || n % 29 === 3);
		const status = n % 97 === 0 ? "draft" : n % 29 === 3 ? "sent" : n % 47 === 5 ? "spam" : n % 41 === 9 ? "trash" : "received";
		const folderId = inbound && status === "received" && n % 11 === 0 ? folderIds[(n / 11) % folderIds.length] : null;
		standalone.push(rows.length);
		add({
			who: correspondents[n % correspondents.length],
			subject: subjects[n % subjects.length],
			inbound,
			status,
			folderId,
		});
	}

	// One recent standalone inbox message is snoozed.
	const snoozed = standalone.map((index) => rows[index]).find((row) => row.direction === "inbound" && row.status === "received" && !row.folderId && row.createdAt!.getTime() > now - 250 * MINUTES_BETWEEN_MESSAGES * 60_000);
	if (snoozed) {
		snoozed.snoozedUntil = new Date(now + 2 * 86_400_000);
		snoozed.read = true;
	}

	return { rows, attachments, correspondents };
}

/** A few small inbound messages for the shared mailboxes, so each permission level has something to read. */
export function buildSharedMessages(input: { now: number; ownerId: string; key: string; mailboxId: string; address: string }): MessageInsert[] {
	return Array.from({ length: 3 }, (_, index) => {
		const id = `${NATIVE_FIXTURE_PREFIX}shared-${input.key}-${index + 1}`;
		const subject = `${subjects[(index * 5) % subjects.length]} (${input.key})`;
		const text = paragraphs[index % paragraphs.length];
		return {
			id,
			userId: input.ownerId,
			mailboxId: input.mailboxId,
			direction: "inbound" as const,
			providerMessageId: `<${id}@native.test>`,
			fromAddr: correspondents[index % correspondents.length],
			toAddr: `"Shared ${input.key}" <${input.address}>`,
			subject,
			snippet: buildSnippet(text, null),
			textBody: text,
			sizeBytes: estimateMessageSize({ subject, text }),
			status: "received",
			read: index !== 0,
			threadId: `<${id}@native.test>`,
			createdAt: new Date(input.now - (index + 1) * 3 * 3_600_000),
		};
	});
}
