import { getEnv } from "@/lib/cloudflare";
import { requireUser } from "@/lib/auth/cookies";
import { getReceivingSetup, postReceivingSetup } from "@/lib/domains/admin-providers";

type Params = { params: Promise<{ id: string; provider: string }> };

/** Setup status for a receiving provider: a checklist of what exists and what is missing. */
export async function GET(request: Request, { params }: Params) {
	const { id, provider } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return getReceivingSetup({ env, user, request }, id, provider);
}

/** Creates what the provider needs and points the domain's MX at it. 409 MX_CONFLICT asks the caller to confirm replacing other MX records. */
export async function POST(request: Request, { params }: Params) {
	const { id, provider } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return postReceivingSetup({ env, user, request }, id, provider);
}
