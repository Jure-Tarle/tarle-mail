import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { forgetRemoteContentSender, getRemoteContent, trustRemoteContentSender, updateRemoteContent } from "@/lib/settings/user-settings";

export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	return getRemoteContent(env, auth.user, request);
}

export async function PATCH(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	return updateRemoteContent(env, auth.user, request);
}

/** Remembers that the user allowed remote content from one sender. */
export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	return trustRemoteContentSender(env, auth.user, request);
}

export async function DELETE(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	return forgetRemoteContentSender(env, auth.user, request);
}
