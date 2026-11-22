import { createWebhook, listWebhooks } from "@/lib/admin-system/webhooks";
import { authorizeWebhookAdmin } from "./utils";

export async function GET(request: Request) {
	const access = await authorizeWebhookAdmin(request, false);
	if (access.error) return access.error;
	return listWebhooks(access.env, access.user.id);
}

export async function POST(request: Request) {
	const access = await authorizeWebhookAdmin(request, true);
	if (access.error) return access.error;
	return createWebhook(access.env, access.user.id, request);
}
