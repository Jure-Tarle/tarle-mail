import { authenticateDomainAdmin } from "@/lib/domains/admin-native";
import { addDomain, listDomains } from "@/lib/domains/admin-domains";

export async function GET(request: Request) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	return listDomains(ctx, new URL(request.url).searchParams.get("includeDns") === "true");
}

export async function POST(request: Request) {
	const ctx = await authenticateDomainAdmin(request);
	if (ctx instanceof Response) return ctx;
	return addDomain(ctx);
}
