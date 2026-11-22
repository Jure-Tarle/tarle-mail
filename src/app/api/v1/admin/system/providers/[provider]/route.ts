import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { updateProviderLimit } from "@/lib/admin-system/providers";

/** Sets a provider's daily and monthly caps (`{ limit }`). A body with credentials is `400`: they are web only. */
export async function PUT(request: Request, { params }: { params: Promise<{ provider: string }> }) {
	const { provider } = await params;
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return updateProviderLimit(access.env, provider, request);
}
