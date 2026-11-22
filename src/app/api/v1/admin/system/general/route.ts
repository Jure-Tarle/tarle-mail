import { getGeneralSettings, updateGeneralSettings } from "@/lib/admin-system/general";
import { authorizeAdminSystem } from "@/lib/admin-system/auth";

/** Same as `GET /api/admin/general`. */
export async function GET(request: Request) {
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return getGeneralSettings(access.env);
}

/** Same as `PUT /api/admin/general`. */
export async function PUT(request: Request) {
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return updateGeneralSettings(access.env, request);
}
