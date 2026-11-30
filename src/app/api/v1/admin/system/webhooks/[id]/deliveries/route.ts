import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { listWebhookDeliveries } from "@/lib/admin-system/webhooks";

/** Same as `GET /api/webhooks/[id]/deliveries`. */
export async function GET(request: Request, { params }: { params: Promise<{ id: string }> }) {
	const { id } = await params;
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return listWebhookDeliveries(access.env, access.user.id, id, request);
}
