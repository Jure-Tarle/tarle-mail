import { authenticateNativeAdmin } from "@/lib/admin/native-admin";
import { createAccount, listAccounts, removeAccounts } from "@/lib/admin/accounts";
import { getEnv } from "@/lib/cloudflare";

/** Native admin account list, create and soft delete: the web `/api/accounts` handlers behind `admin:users`. */
export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "accounts");
	if (auth instanceof Response) return auth;
	return listAccounts(env);
}

export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "accounts");
	if (auth instanceof Response) return auth;
	return createAccount(env, auth.user, request);
}

export async function DELETE(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "accounts");
	if (auth instanceof Response) return auth;
	return removeAccounts(env, auth.user, request);
}
