import { getEnv } from "@/lib/cloudflare";
import { requireUser } from "@/lib/auth/cookies";
import { getHealth, repairHealth } from "@/lib/domains/admin-domains";

type Params = { params: Promise<{ id: string }> };

/** Compares the domain's DNS and routing with what its providers need. Read-only. */
export async function GET(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return getHealth({ env, user, request }, id);
}

/** Applies the repairs the admin confirmed, listed by the keys the health check returned. */
export async function POST(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return repairHealth({ env, user, request }, id);
}
