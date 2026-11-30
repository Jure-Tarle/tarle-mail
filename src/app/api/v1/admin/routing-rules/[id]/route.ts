import { authenticateDomainAdmin } from "@/lib/domains/admin-native";
import { deleteRule, updateRule } from "@/lib/domains/admin-routing-rules";

type Params = { params: Promise<{ id: string }> };

export async function PATCH(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id } = await params;
	return updateRule(ctx, id);
}

export async function DELETE(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id } = await params;
	return deleteRule(ctx, id);
}
