import { getAccount, updateAccount } from "@/lib/admin/accounts";
import { getSessionTokenFromRequestHeaders } from "@/lib/auth/session";
import { requireTeamAdmin } from "../utils";
import type { AccountRouteParams } from "./types";

export async function GET(request: Request, { params }: AccountRouteParams) {
	const access = await requireTeamAdmin(request);
	if (access.error) return access.error;
	const { id } = await params;
	return getAccount(access.env, access.user!, id);
}

export async function PATCH(request: Request, { params }: AccountRouteParams) {
	const access = await requireTeamAdmin(request);
	if (access.error) return access.error;
	const { id } = await params;
	return updateAccount(access.env, access.user!, id, request, { kind: "session", sessionToken: getSessionTokenFromRequestHeaders(request) });
}
