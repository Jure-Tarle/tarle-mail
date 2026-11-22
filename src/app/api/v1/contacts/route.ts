import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { createContact, deleteContact, getContacts, updateContact } from "@/lib/contacts/handlers";

export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "contacts");
	if (auth instanceof Response) return auth;
	return getContacts(env, auth.user, request, auth.mailboxIds);
}

export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "contacts");
	if (auth instanceof Response) return auth;
	return createContact(env, auth.user, request, auth.mailboxIds);
}

export async function PATCH(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "contacts");
	if (auth instanceof Response) return auth;
	return updateContact(env, auth.user, request, auth.mailboxIds);
}

export async function DELETE(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "contacts");
	if (auth instanceof Response) return auth;
	return deleteContact(env, auth.user, request, auth.mailboxIds);
}
