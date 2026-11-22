import { authenticateNativeAdmin } from "@/lib/admin/native-admin";
import { getMailboxStorage } from "@/lib/admin/mailboxes";
import { getEnv } from "@/lib/cloudflare";

type RouteParams = { params: Promise<{ id: string }> };

/** `?detail=1` adds the per-folder breakdown, as on the web. */
export async function GET(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "none");
	if (auth instanceof Response) return auth;
	return getMailboxStorage(env, auth.user, id, new URL(request.url).searchParams.get("detail") === "1");
}
