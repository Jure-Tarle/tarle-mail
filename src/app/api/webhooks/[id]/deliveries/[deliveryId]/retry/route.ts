import { retryWebhookDelivery } from "@/lib/admin-system/webhooks";
import { authorizeWebhookAdmin } from "../../../../utils";
import type { WebhookDeliveryRouteParams } from "../../../types";

export async function POST(request: Request, { params }: WebhookDeliveryRouteParams) {
	const { id, deliveryId } = await params;
	const access = await authorizeWebhookAdmin(request, false);
	if (access.error) return access.error;
	return retryWebhookDelivery(access.env, access.user.id, id, deliveryId);
}
