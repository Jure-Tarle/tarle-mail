import { createAccountRecovery } from "@/lib/admin/accounts";
import { getSessionTokenFromRequestHeaders } from "@/lib/auth/session";
import { requireTeamAdmin } from "../../utils";
import type { AccountRouteParams } from "../types";

/** One-time passkey enrolment link for another account; see `createAccountRecovery`. */
export async function POST(request: Request, { params }: AccountRouteParams) {
	const access = await requireTeamAdmin(request);
	if (access.error) return access.error;
	const { id } = await params;
	return createAccountRecovery(access.env, access.user!, id, request, { kind: "session", sessionToken: getSessionTokenFromRequestHeaders(request) });
}
