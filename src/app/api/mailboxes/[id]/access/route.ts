import { grantMailboxAccess, listMailboxAccess, revokeMailboxAccess } from "@/lib/admin/mailboxes";
import { requireTeamSharingAdmin } from "@/app/api/accounts/utils";
import type { MailboxAccessRouteParams } from "./types";

export async function GET(request: Request, { params }: MailboxAccessRouteParams) {
	const access = await requireTeamSharingAdmin(request);
	if (access.error) return access.error;
	const { id } = await params;
	return listMailboxAccess(access.env, access.user!, id);
}

export async function POST(request: Request, { params }: MailboxAccessRouteParams) {
	const access = await requireTeamSharingAdmin(request);
	if (access.error) return access.error;
	const { id } = await params;
	return grantMailboxAccess(access.env, access.user!, id, request);
}

export async function DELETE(request: Request, { params }: MailboxAccessRouteParams) {
	const access = await requireTeamSharingAdmin(request);
	if (access.error) return access.error;
	const { id } = await params;
	return revokeMailboxAccess(access.env, access.user!, id, new URL(request.url).searchParams.get("userId"));
}
