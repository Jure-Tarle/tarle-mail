import { authenticateNativeAdmin } from "@/lib/admin/native-admin";
import { getAccount, updateAccount } from "@/lib/admin/accounts";
import { getEnv } from "@/lib/cloudflare";

type RouteParams = { params: Promise<{ id: string }> };

export async function GET(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "accounts");
	if (auth instanceof Response) return auth;
	return getAccount(env, auth.user, id);
}

/** A `password` needs a `stepUpToken` for `admin.password_reset` on this account, minted by this device key. */
export async function PATCH(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "accounts");
	if (auth instanceof Response) return auth;
	return updateAccount(env, auth.user, id, request, { kind: "key", keyId: auth.keyId });
}
