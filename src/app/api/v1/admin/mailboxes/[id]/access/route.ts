import { authenticateNativeAdmin } from "@/lib/admin/native-admin";
import { grantMailboxAccess, listMailboxAccess, revokeMailboxAccess } from "@/lib/admin/mailboxes";
import { getEnv } from "@/lib/cloudflare";

type RouteParams = { params: Promise<{ id: string }> };

export async function GET(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "sharing");
	if (auth instanceof Response) return auth;
	return listMailboxAccess(env, auth.user, id);
}

/** Body `{ userId, permission }`; `permission` is `read_only`, `send_on_behalf`, `send_as` or `full_access`. */
export async function POST(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "sharing");
	if (auth instanceof Response) return auth;
	return grantMailboxAccess(env, auth.user, id, request);
}

/** `?userId=` */
export async function DELETE(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "sharing");
	if (auth instanceof Response) return auth;
	return revokeMailboxAccess(env, auth.user, id, new URL(request.url).searchParams.get("userId"));
}
