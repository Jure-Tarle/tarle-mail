import { authenticateNativeAdmin } from "@/lib/admin/native-admin";
import { changeMailboxOwnership, getMailboxOwnership } from "@/lib/admin/mailboxes";
import { getEnv } from "@/lib/cloudflare";

type RouteParams = { params: Promise<{ id: string }> };

export async function GET(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "sharing");
	if (auth instanceof Response) return auth;
	return getMailboxOwnership(env, auth.user, id);
}

/** The primary mailbox of an account answers 409. */
export async function POST(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "sharing");
	if (auth instanceof Response) return auth;
	return changeMailboxOwnership(env, auth.user, id, request);
}
