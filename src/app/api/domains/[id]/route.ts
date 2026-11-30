import { getEnv } from "@/lib/cloudflare";
import { requireUser } from "@/lib/auth/cookies";
import { deleteDomain, getDomain, patchDomain } from "@/lib/domains/admin-domains";

type Params = { params: Promise<{ id: string }> };

export async function GET(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return getDomain({ env, user, request }, id);
}

/** Clears the "DNS skipped" warning once the operator has set the records themselves. */
export async function PATCH(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return patchDomain({ env, user, request }, id);
}

export async function DELETE(request: Request, { params }: Params) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return deleteDomain({ env, user, request }, id);
}
