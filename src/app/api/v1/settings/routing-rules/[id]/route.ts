import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { deleteRoutingRule, updateRoutingRule } from "@/lib/settings/mailbox-settings";

type RouteParams = { params: Promise<{ id: string }> };

export async function PATCH(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	return updateRoutingRule(env, auth.user, id, request, auth.mailboxIds);
}

export async function DELETE(request: Request, { params }: RouteParams) {
	const { id } = await params;
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	return deleteRoutingRule(env, auth.user, id, auth.mailboxIds);
}
