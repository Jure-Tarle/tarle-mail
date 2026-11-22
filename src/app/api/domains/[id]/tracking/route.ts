import { getEnv } from "@/lib/cloudflare";
import { requireSessionUser } from "@/lib/api/auth";
import { getTracking, putTracking } from "@/lib/domains/admin-domains";

type Params = { params: Promise<{ id: string }> };

export async function GET(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const auth = await requireSessionUser(env, request);
	if (auth.error) return auth.error;
	return getTracking({ env, user: auth.user, request }, id);
}

/** Sets (or clears, with an empty hostname) the host that serves this domain's read-receipt pixels. */
export async function PUT(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const auth = await requireSessionUser(env, request);
	if (auth.error) return auth.error;
	return putTracking({ env, user: auth.user, request }, id);
}
