import { authenticateDomainAdmin } from "@/lib/domains/admin-native";
import { getReceivingSetup, postReceivingSetup } from "@/lib/domains/admin-providers";

type Params = { params: Promise<{ id: string; provider: string }> };

export async function GET(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id, provider } = await params;
	return getReceivingSetup(ctx, id, provider);
}

export async function POST(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id, provider } = await params;
	return postReceivingSetup(ctx, id, provider);
}
