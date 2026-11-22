import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { getUsage, updateUsageSettings } from "@/lib/admin-system/usage";

/** Same as `GET /api/admin/usage`. */
export async function GET(request: Request) {
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return getUsage(access.env, request, access.user.timeZone);
}

/** Same as `PUT /api/admin/usage`. */
export async function PUT(request: Request) {
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return updateUsageSettings(access.env, request);
}
