import { listWebhookDeliveries } from "@/lib/admin-system/webhooks";
import { authorizeWebhookAdmin } from "../../utils";
import type { WebhookRouteParams } from "../types";

export async function GET(request: Request, { params }: WebhookRouteParams) {
	const { id } = await params;
	const access = await authorizeWebhookAdmin(request, false);
	if (access.error) return access.error;
	return listWebhookDeliveries(access.env, access.user.id, id, request);
}
