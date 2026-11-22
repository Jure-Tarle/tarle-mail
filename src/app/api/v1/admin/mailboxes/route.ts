import { authenticateNativeAdmin } from "@/lib/admin/native-admin";
import { createMailbox } from "@/lib/admin/mailboxes";
import { getEnv } from "@/lib/cloudflare";

/** Native admin mailbox create: the web `POST /api/mailboxes` handler behind `admin:users`. */
export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeAdmin(env, request, "none");
	if (auth instanceof Response) return auth;
	return createMailbox(env, auth.user, request);
}
