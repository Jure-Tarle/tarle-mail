import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { removeBackup } from "@/lib/admin-system/backups";

/** Same as `DELETE /api/backups/[id]`. There is no restore and no download here: both stay web only. */
export async function DELETE(request: Request, { params }: { params: Promise<{ id: string }> }) {
	const { id } = await params;
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return removeBackup(access.env, id);
}
