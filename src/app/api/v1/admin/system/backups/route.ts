import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { createBackup, getBackups } from "@/lib/admin-system/backups";

/** Same as `GET /api/backups`: settings, backups and whether backups are configured. */
export async function GET(request: Request) {
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return getBackups(access.env);
}

/** Same as `POST /api/backups`: runs a manual backup. */
export async function POST(request: Request) {
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return createBackup(access.env, access.user.id);
}
