import { authenticateNativeAdmin } from "@/lib/admin/native-admin";
import { deleteMailbox } from "@/lib/admin/mailboxes";
import { getEnv } from "@/lib/cloudflare";
import { getMailboxSettings, updateMailboxSettings } from "@/lib/settings/mailbox-settings";

type RouteParams = { params: Promise<{ id: string }> };

/** The web `GET /api/mailboxes/[id]` handler: the mailbox with the admin's permission on it; `404` without read access. */
export async function GET(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "none");
	if (auth instanceof Response) return auth;
	return getMailboxSettings(env, auth.user, id);
}

/** The web `PATCH /api/mailboxes/[id]` handler, including the storage and send limits (admins only). */
export async function PATCH(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "none");
	if (auth instanceof Response) return auth;
	return updateMailboxSettings(env, auth.user, id, request);
}

export async function DELETE(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "none");
	if (auth instanceof Response) return auth;
	return deleteMailbox(env, auth.user, id);
}
