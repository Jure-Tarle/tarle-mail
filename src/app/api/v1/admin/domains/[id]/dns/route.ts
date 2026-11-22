import { authenticateDomainAdmin } from "@/lib/domains/admin-native";
import { getDns } from "@/lib/domains/admin-domains";

type Params = { params: Promise<{ id: string }> };

export async function GET(request: Request, { params }: Params) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	const { id } = await params;
	return getDns(ctx, id);
}
