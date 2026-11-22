import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { listAuditLogs } from "@/lib/admin-system/audit";

/** Same as `GET /api/audit-logs`; `limit` is at most 200, `offset` pages through older entries. */
export async function GET(request: Request) {
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return listAuditLogs(access.env, request);
}
