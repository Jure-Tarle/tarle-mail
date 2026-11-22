import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { getAiUsage } from "@/lib/admin-system/usage";

/** Same as `GET /api/admin/ai-usage`. */
export async function GET(request: Request) {
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return getAiUsage(access.env, request, access.user.timeZone);
}
