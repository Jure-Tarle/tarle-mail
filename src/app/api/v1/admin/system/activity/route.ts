import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { listActivity } from "@/lib/admin-system/audit";

/** Same as `GET /api/activity`; `limit` is at most 200, `offset` pages through older entries. */
export async function GET(request: Request) {
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return listActivity(access.env, request);
}
