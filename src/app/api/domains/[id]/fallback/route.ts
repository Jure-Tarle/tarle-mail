import { getEnv } from "@/lib/cloudflare";
import { requireUser } from "@/lib/auth/cookies";
import { getFallback, putFallback } from "@/lib/domains/admin-domains";

type Params = { params: Promise<{ id: string }> };

/** The providers tried, in order, when this domain's sending provider is over its limit or unavailable. */
export async function GET(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return getFallback({ env, user, request }, id);
}

/** Replaces the ordered fallback list. The domain's own provider is not a fallback for itself. */
export async function PUT(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return putFallback({ env, user, request }, id);
}
