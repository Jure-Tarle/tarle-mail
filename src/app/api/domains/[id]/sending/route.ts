import { getEnv } from "@/lib/cloudflare";
import { requireUser } from "@/lib/auth/cookies";
import { deleteSending, getSending, putSending } from "@/lib/domains/admin-providers";

type Params = { params: Promise<{ id: string }> };

/**
 * Chooses what sends mail for this domain. Receiving is unaffected, except that
 * Cloudflare sending refuses while another service's MX records exist: that is a
 * 409 MX_CONFLICT (the choice is still saved) until the caller retries with replaceMx.
 */
export async function PUT(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return putSending({ env, user, request }, id);
}

/** Which providers have leftover configuration for this domain (null = could not tell). */
export async function GET(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return getSending({ env, user, request }, id);
}

/** Removes the config of a provider this domain is not using. */
export async function DELETE(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return deleteSending({ env, user, request }, id);
}
