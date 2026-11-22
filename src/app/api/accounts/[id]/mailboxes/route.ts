import { listAccountMailboxes } from "@/lib/admin/accounts";
import { requireTeamAdmin } from "../../utils";
import type { AccountRouteParams } from "../types";

export async function GET(request: Request, { params }: AccountRouteParams) {
	const access = await requireTeamAdmin(request);
	if (access.error) return access.error;
	const { id } = await params;
	return listAccountMailboxes(access.env, access.user!, id);
}
