import { authenticateDomainAdmin } from "@/lib/domains/admin-native";
import { checkDomain } from "@/lib/domains/admin-domains";

export async function POST(request: Request) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	return checkDomain(ctx);
}
