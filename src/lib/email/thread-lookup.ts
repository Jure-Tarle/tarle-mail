/** RFC 5322 Message-IDs are compared without their angle brackets or surrounding space. */
export function normalizeMessageId(value: string | null | undefined): string | null {
	const trimmed = (value ?? "").trim().replace(/^<|>$/g, "").trim();
	return trimmed || null;
}

/** The longest Message-ID Tarle Mail accepts from a client, without angle brackets. */
export const MAX_CLIENT_MESSAGE_ID_LENGTH = 255;

const ATEXT = "[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+";
const DOT_ATOM = `${ATEXT}(?:\\.${ATEXT})*`;
const CLIENT_MESSAGE_ID = new RegExp(`^${DOT_ATOM}@(?:${DOT_ATOM}|\\[[\\x21-\\x5a\\x5e-\\x7e]*\\])$`);

/**
 * A client-chosen Message-ID in RFC 5322 `msg-id` form (`id-left "@" id-right`, no comments or
 * folding), with or without its angle brackets, capped at {@link MAX_CLIENT_MESSAGE_ID_LENGTH}.
 * Returns it without brackets, or null when it is not one single valid id.
 */
export function parseClientMessageId(value: unknown): string | null {
	if (typeof value !== "string") return null;
	const trimmed = value.trim();
	const bracketed = trimmed.startsWith("<") || trimmed.endsWith(">");
	if (bracketed && !(trimmed.startsWith("<") && trimmed.endsWith(">"))) return null;
	const id = bracketed ? trimmed.slice(1, -1) : trimmed;
	return id.length <= MAX_CLIENT_MESSAGE_ID_LENGTH && CLIENT_MESSAGE_ID.test(id) ? id : null;
}

/** Keep the parent, thread root, and newest ancestors within D1's 100 parameter limit. */
export function selectThreadLookupIds(inReplyTo: string | null | undefined, references: string[]): string[] {
	const MAX_THREAD_LOOKUP_IDS = 40; // One mailbox parameter plus two variants per ID: at most 81.
	const candidates = new Set<string>();
	const add = (value: string | null | undefined) => {
		const id = normalizeMessageId(value);
		if (id) candidates.add(id);
	};

	add(inReplyTo);
	add(references[0]);
	for (let index = references.length - 1; index >= 1 && candidates.size < MAX_THREAD_LOOKUP_IDS; index--) {
		add(references[index]);
	}
	return Array.from(candidates);
}
