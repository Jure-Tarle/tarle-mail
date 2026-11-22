import { authenticateDomainAdmin } from "@/lib/domains/admin-native";
import { deleteBimi, getBimi, putBimi } from "@/lib/domains/admin-domains";

type Params = { params: Promise<{ id: string }> };

export async function GET(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id } = await params;
	return getBimi(ctx, id);
}

export async function PUT(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id } = await params;
	return putBimi(ctx, id);
}

export async function DELETE(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id } = await params;
	return deleteBimi(ctx, id);
}
