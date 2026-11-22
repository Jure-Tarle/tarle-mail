import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { createWebhook, listWebhooks } from "@/lib/admin-system/webhooks";

/** Same as `GET /api/webhooks`. */
export async function GET(request: Request) {
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return listWebhooks(access.env, access.user.id);
}

/** Same as `POST /api/webhooks`; the signing secret is in this answer only. */
export async function POST(request: Request) {
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return createWebhook(access.env, access.user.id, request);
}
