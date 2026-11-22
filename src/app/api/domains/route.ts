import { NextRequest } from "next/server";
import { getEnv } from "@/lib/cloudflare";
import { requireUser } from "@/lib/auth/cookies";
import { addDomain, listDomains } from "@/lib/domains/admin-domains";

export async function GET(request: NextRequest) {
	const env = getEnv();
	const user = await requireUser(env, request);
	return listDomains({ env, user, request }, request.nextUrl.searchParams.get("includeDns") === "true");
}

export async function POST(request: Request) {
	const env = getEnv();
	const user = await requireUser(env, request);
	return addDomain({ env, user, request });
}
