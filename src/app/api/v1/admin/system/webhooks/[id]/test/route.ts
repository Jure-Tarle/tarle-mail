import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { testWebhook } from "@/lib/admin-system/webhooks";

/** Same as `POST /api/webhooks/[id]/test`. */
export async function POST(request: Request, { params }: { params: Promise<{ id: string }> }) {
	const { id } = await params;
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return testWebhook(access.env, access.user.id, id);
}
