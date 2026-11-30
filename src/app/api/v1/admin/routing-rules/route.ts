import { authenticateDomainAdmin } from "@/lib/domains/admin-native";
import { createRule, listRules } from "@/lib/domains/admin-routing-rules";

export async function GET(request: Request) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	return listRules(ctx, new URL(request.url).searchParams);
}

export async function POST(request: Request) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	return createRule(ctx);
}
