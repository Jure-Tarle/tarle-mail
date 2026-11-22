import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { getContactAvatar } from "@/lib/contacts/handlers";

/** Reading only; setting or removing a contact's avatar stays in the web app. */
export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "contacts");
	if (auth instanceof Response) return auth;
	return getContactAvatar(env, auth.user, request, auth.mailboxIds);
}
