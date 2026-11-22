import { requireSessionUser } from "@/lib/api/auth";
import { getEnv } from "@/lib/cloudflare";
import { deleteRule, updateRule } from "@/lib/domains/admin-routing-rules";
import type { DomainRoutingRuleRouteParams } from "./types";

async function context(request: Request) {
	const env = getEnv();
	const auth = await requireSessionUser(env, request);
	if (auth.error) return { error: auth.error } as const;
	return { ctx: { env, user: auth.user, request }, error: null } as const;
}

export async function PATCH(request: Request, { params }: DomainRoutingRuleRouteParams) {
	const { id } = await params;
	const auth = await context(request);
	if (auth.error) return auth.error;
	return updateRule(auth.ctx, id);
}

export async function DELETE(request: Request, { params }: DomainRoutingRuleRouteParams) {
	const { id } = await params;
	const auth = await context(request);
	if (auth.error) return auth.error;
	return deleteRule(auth.ctx, id);
}
