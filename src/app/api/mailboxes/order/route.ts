import { requireUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { saveOrder } from "@/lib/settings/mailbox-settings";

export async function PUT(request: Request) {
	const env = getEnv();
	const user = await requireUser(env, request);
	return saveOrder(env, user, request);
}
