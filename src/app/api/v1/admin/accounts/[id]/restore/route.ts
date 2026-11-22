import { authenticateNativeAdmin } from "@/lib/admin/native-admin";
import { restoreAccountById } from "@/lib/admin/accounts";
import { getEnv } from "@/lib/cloudflare";

type RouteParams = { params: Promise<{ id: string }> };

export async function POST(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "accounts");
	if (auth instanceof Response) return auth;
	return restoreAccountById(env, auth.user, id);
}
