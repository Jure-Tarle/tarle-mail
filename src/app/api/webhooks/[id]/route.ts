import { deleteWebhook, getWebhook, updateWebhook } from "@/lib/admin-system/webhooks";
import { authorizeWebhookAdmin } from "../utils";
import type { WebhookRouteParams } from "./types";

export async function GET(request: Request, { params }: WebhookRouteParams) {
	const { id } = await params;
	const access = await authorizeWebhookAdmin(request, false);
	if (access.error) return access.error;
	return getWebhook(access.env, access.user.id, id);
}

export async function PATCH(request: Request, { params }: WebhookRouteParams) {
	const { id } = await params;
	const access = await authorizeWebhookAdmin(request, true);
	if (access.error) return access.error;
	return updateWebhook(access.env, access.user.id, id, request);
}

export async function DELETE(request: Request, { params }: WebhookRouteParams) {
	const { id } = await params;
	const access = await authorizeWebhookAdmin(request, true);
	if (access.error) return access.error;
	return deleteWebhook(access.env, access.user.id, id);
}
