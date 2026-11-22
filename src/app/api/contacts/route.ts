import { requireUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { createContact, deleteContact, getContacts, updateContact } from "@/lib/contacts/handlers";

export async function GET(request: Request) {
	const env = getEnv();
	return getContacts(env, await requireUser(env, request), request);
}

export async function POST(request: Request) {
	const env = getEnv();
	return createContact(env, await requireUser(env, request), request);
}

export async function PATCH(request: Request) {
	const env = getEnv();
	return updateContact(env, await requireUser(env, request), request);
}

export async function DELETE(request: Request) {
	const env = getEnv();
	return deleteContact(env, await requireUser(env, request), request);
}
