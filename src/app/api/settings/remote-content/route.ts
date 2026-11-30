import { requireSessionUser } from "@/lib/api/auth";
import { getEnv } from "@/lib/cloudflare";
import { forgetRemoteContentSender, getRemoteContent, trustRemoteContentSender, updateRemoteContent } from "@/lib/settings/user-settings";

export async function GET(request: Request) {
	const env = getEnv();
	const auth = await requireSessionUser(env, request);
	if (auth.error) return auth.error;
	return getRemoteContent(env, auth.user, request);
}

export async function PATCH(request: Request) {
	const env = getEnv();
	const auth = await requireSessionUser(env, request);
	if (auth.error) return auth.error;
	return updateRemoteContent(env, auth.user, request);
}

export async function POST(request: Request) {
	const env = getEnv();
	const auth = await requireSessionUser(env, request);
	if (auth.error) return auth.error;
	return trustRemoteContentSender(env, auth.user, request);
}

export async function DELETE(request: Request) {
	const env = getEnv();
	const auth = await requireSessionUser(env, request);
	if (auth.error) return auth.error;
	return forgetRemoteContentSender(env, auth.user, request);
}
