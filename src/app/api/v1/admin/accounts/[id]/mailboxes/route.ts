import { authenticateNativeAdmin } from "@/lib/admin/native-admin";
import { listAccountMailboxes } from "@/lib/admin/accounts";
import { getEnv } from "@/lib/cloudflare";

type RouteParams = { params: Promise<{ id: string }> };

/** `{ mailboxes: [{ id, localPart, displayName, domainId, hostname }] }` of the account; `404` unless it is the admin's own or one they may manage. */
export async function GET(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "accounts");
	if (auth instanceof Response) return auth;
	return listAccountMailboxes(env, auth.user, id);
}
