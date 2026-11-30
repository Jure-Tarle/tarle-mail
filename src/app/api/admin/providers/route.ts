import { listProviders } from "@/lib/admin-system/providers";
import { authorizeProviderAdmin } from "@/lib/providers/access";

/** Every sending provider's state: set up or not, a masked summary, its caps and what it has sent. No secrets. */
export async function GET(request: Request) {
	const access = await authorizeProviderAdmin(request, false);
	if (access.error) return access.error;
	return listProviders(access.env);
}
