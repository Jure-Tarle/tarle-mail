import { getEnv } from "@/lib/cloudflare";
import { requireSessionUser } from "@/lib/api/auth";
import { deleteBimi, getBimi, putBimi } from "@/lib/domains/admin-domains";

type Params = { params: Promise<{ id: string }> };

async function context(request: Request) {
	const env = getEnv();
	const auth = await requireSessionUser(env, request);
	if (auth.error) return { error: auth.error } as const;
	return { ctx: { env, user: auth.user, request }, error: null } as const;
}

/** The domain's own BIMI logo and what its DNS needs for mail apps to show it. */
export async function GET(request: Request, { params }: Params) {
	const auth = await context(request);
	if (auth.error) return auth.error;
	return getBimi(auth.ctx, (await params).id);
}

/** Stores a square SVG Tiny PS logo and points the domain's default._bimi record at it. */
export async function PUT(request: Request, { params }: Params) {
	const auth = await context(request);
	if (auth.error) return auth.error;
	return putBimi(auth.ctx, (await params).id);
}

export async function DELETE(request: Request, { params }: Params) {
	const auth = await context(request);
	if (auth.error) return auth.error;
	return deleteBimi(auth.ctx, (await params).id);
}
