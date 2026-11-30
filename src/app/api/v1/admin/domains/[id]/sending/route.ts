import { authenticateDomainAdmin } from "@/lib/domains/admin-native";
import { deleteSending, getSending, putSending } from "@/lib/domains/admin-providers";

type Params = { params: Promise<{ id: string }> };

export async function GET(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id } = await params;
	return getSending(ctx, id);
}

export async function PUT(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id } = await params;
	return putSending(ctx, id);
}

export async function DELETE(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id } = await params;
	return deleteSending(ctx, id);
}
