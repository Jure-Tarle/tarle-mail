import type { MailboxPermission } from "./types";

const permissionRank: Record<MailboxPermission, number> = {
	read_only: 1,
	send_on_behalf: 2,
	send_as: 3,
	full_access: 4,
};

export function hasMailboxPermission(permission: MailboxPermission, required: MailboxPermission): boolean {
	return permissionRank[permission] >= permissionRank[required];
}

type Candidate = { id: string; name: string; email: string; disabled: boolean };

/**
 * Active users who may send on a mailbox's behalf: its owner, and on a shared mailbox everyone
 * delegated at least `send_on_behalf`. Same rule as calling `getMailboxAccessLevel` per user,
 * without a database round trip per candidate.
 */
export function pickMailboxSenders(
	candidates: Candidate[],
	mailbox: { userId: string; type: string },
	delegated: { userId: string; permission: MailboxPermission }[],
	sharingEnabled: boolean,
) {
	const canSend = new Set(mailbox.type === "shared" && sharingEnabled
		? delegated.filter((row) => hasMailboxPermission(row.permission, "send_on_behalf")).map((row) => row.userId)
		: []);
	return candidates
		.filter((candidate) => !candidate.disabled && (candidate.id === mailbox.userId || canSend.has(candidate.id)))
		.map(({ id, name, email }) => ({ id, name, email }));
}
