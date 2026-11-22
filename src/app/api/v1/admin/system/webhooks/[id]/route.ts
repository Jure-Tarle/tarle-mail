import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { deleteWebhook, getWebhook, updateWebhook } from "@/lib/admin-system/webhooks";

type Params = { params: Promise<{ id: string }> };

/** Same as `GET /api/webhooks/[id]`. */
export async function GET(request: Request, { params }: Params) {
	const { id } = await params;
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return getWebhook(access.env, access.user.id, id);
}

/** Same as `PATCH /api/webhooks/[id]`; `rotateSecret: true` returns the new secret once. */
export async function PATCH(request: Request, { params }: Params) {
	const { id } = await params;
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return updateWebhook(access.env, access.user.id, id, request);
}

/** Same as `DELETE /api/webhooks/[id]`. */
export async function DELETE(request: Request, { params }: Params) {
	const { id } = await params;
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return deleteWebhook(access.env, access.user.id, id);
}
