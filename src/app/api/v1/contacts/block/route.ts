import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { blockContactForMailbox, unblockContactForMailbox } from "@/lib/contacts/handlers";

export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "contacts");
	if (auth instanceof Response) return auth;
	return blockContactForMailbox(env, auth.user, request, auth.mailboxIds);
}

/** Unblock exists on the native API only; the web app has no unblock yet. */
export async function DELETE(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "contacts");
	if (auth instanceof Response) return auth;
	return unblockContactForMailbox(env, auth.user, request, auth.mailboxIds);
}
