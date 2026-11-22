import { authenticateNativeAdmin } from "@/lib/admin/native-admin";
import { createAccountRecovery } from "@/lib/admin/accounts";
import { getEnv } from "@/lib/cloudflare";

type RouteParams = { params: Promise<{ id: string }> };

/** Body `{ stepUpToken }` for `admin.recovery_link` on this account, minted by this device key. */
export async function POST(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "accounts");
	if (auth instanceof Response) return auth;
	return createAccountRecovery(env, auth.user, id, request, { kind: "key", keyId: auth.keyId });
}
