import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { searchContactSuggestions } from "@/lib/contacts/handlers";

export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "contacts");
	if (auth instanceof Response) return auth;
	return searchContactSuggestions(env, auth.user, request, auth.mailboxIds);
}
