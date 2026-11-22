import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { listProviders } from "@/lib/admin-system/providers";

/** Same as `GET /api/admin/providers`: status, masked summary, caps and usage; never credentials. */
export async function GET(request: Request) {
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return listProviders(access.env);
}
