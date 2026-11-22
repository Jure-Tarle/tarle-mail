import { deleteMailbox } from "@/lib/admin/mailboxes";
import { requireUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { getMailboxSettings, updateMailboxSettings } from "@/lib/settings/mailbox-settings";
import type { MailboxRouteParams } from "./types";

export async function GET(request: Request, { params }: MailboxRouteParams) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return getMailboxSettings(env, user, id);
}

export async function PATCH(request: Request, { params }: MailboxRouteParams) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return updateMailboxSettings(env, user, id, request);
}

export async function DELETE(request: Request, { params }: MailboxRouteParams) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return deleteMailbox(env, user, id);
}
