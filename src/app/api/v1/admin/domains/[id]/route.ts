import { authenticateDomainAdmin } from "@/lib/domains/admin-native";
import { deleteDomain, getDomain, patchDomain } from "@/lib/domains/admin-domains";

type Params = { params: Promise<{ id: string }> };

export async function GET(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id } = await params;
	return getDomain(ctx, id);
}

export async function PATCH(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id } = await params;
	return patchDomain(ctx, id);
}

export async function DELETE(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id } = await params;
	return deleteDomain(ctx, id);
}
