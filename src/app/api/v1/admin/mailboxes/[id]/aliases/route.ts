import { authenticateNativeAdmin } from "@/lib/admin/native-admin";
import { addAlias, listAliases, removeAlias } from "@/lib/admin/mailboxes";
import { getEnv } from "@/lib/cloudflare";

type RouteParams = { params: Promise<{ id: string }> };

export async function GET(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "none");
	if (auth instanceof Response) return auth;
	return listAliases(env, auth.user, id);
}

export async function POST(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "none");
	if (auth instanceof Response) return auth;
	return addAlias(env, auth.user, id, request);
}

/** `?aliasId=` */
export async function DELETE(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "none");
	if (auth instanceof Response) return auth;
	return removeAlias(env, auth.user, id, new URL(request.url).searchParams.get("aliasId"));
}
