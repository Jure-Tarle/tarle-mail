import { requireUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { checkDomain } from "@/lib/domains/admin-domains";

export async function POST(request: Request) {
	const env = getEnv();
	const user = await requireUser(env, request);
	return checkDomain({ env, user, request });
}
