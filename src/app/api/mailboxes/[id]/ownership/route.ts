import { changeMailboxOwnership, getMailboxOwnership } from "@/lib/admin/mailboxes";
import { requireTeamSharingAdmin } from "@/app/api/accounts/utils";
import type { MailboxRouteParams } from "../types";

/** What the admin may do with this mailbox's type and owner, and who could own it. */
export async function GET(request: Request, { params }: MailboxRouteParams) {
	const access = await requireTeamSharingAdmin(request);
	if (access.error) return access.error;
	const { id } = await params;
	return getMailboxOwnership(access.env, access.user!, id);
}

/** Turns a personal mailbox into a shared one, or gives a mailbox to one person; see `changeMailboxOwnership`. */
export async function POST(request: Request, { params }: MailboxRouteParams) {
	const access = await requireTeamSharingAdmin(request);
	if (access.error) return access.error;
	const { id } = await params;
	return changeMailboxOwnership(access.env, access.user!, id, request);
}
