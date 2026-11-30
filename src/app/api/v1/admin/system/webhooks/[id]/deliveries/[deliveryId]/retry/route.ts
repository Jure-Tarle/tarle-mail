import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { retryWebhookDelivery } from "@/lib/admin-system/webhooks";

/** Same as `POST /api/webhooks/[id]/deliveries/[deliveryId]/retry`. */
export async function POST(request: Request, { params }: { params: Promise<{ id: string; deliveryId: string }> }) {
	const { id, deliveryId } = await params;
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return retryWebhookDelivery(access.env, access.user.id, id, deliveryId);
}
