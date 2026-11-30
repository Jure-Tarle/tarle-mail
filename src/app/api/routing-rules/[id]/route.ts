import { requireUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { deleteRoutingRule, updateRoutingRule } from "@/lib/settings/mailbox-settings";
import type { RoutingRuleRouteParams } from "./types";

export async function PATCH(request: Request, { params }: RoutingRuleRouteParams) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return updateRoutingRule(env, user, id, request);
}

export async function DELETE(request: Request, { params }: RoutingRuleRouteParams) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return deleteRoutingRule(env, user, id);
}
