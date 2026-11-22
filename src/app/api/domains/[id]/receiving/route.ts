import { getEnv } from "@/lib/cloudflare";
import { requireUser } from "@/lib/auth/cookies";
import { deleteReceiving, getReceiving, putReceiving } from "@/lib/domains/admin-providers";

type Params = { params: Promise<{ id: string }> };

/** Chooses which provider receives mail for this domain. DNS is changed by that provider's own Setup. */
export async function PUT(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return putReceiving({ env, user, request }, id);
}

/** Which providers still have receiving configuration for this domain. */
export async function GET(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return getReceiving({ env, user, request }, id);
}

/** Removes the configuration of a provider this domain is not receiving through. */
export async function DELETE(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return deleteReceiving({ env, user, request }, id);
}
