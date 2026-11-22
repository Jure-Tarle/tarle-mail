import { restoreAccountById } from "@/lib/admin/accounts";
import { requireTeamAdmin } from "../../utils";
import type { AccountRouteParams } from "../types";

export async function POST(request: Request, { params }: AccountRouteParams) {
	const access = await requireTeamAdmin(request);
	if (access.error) return access.error;
	const { id } = await params;
	return restoreAccountById(access.env, access.user!, id);
}
