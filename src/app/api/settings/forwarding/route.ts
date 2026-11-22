import { requireUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { updateForwarding } from "@/lib/settings/user-settings";

export async function PATCH(request: Request) {
	const env = getEnv();
	const user = await requireUser(env, request);
	return updateForwarding(env, user, request);
}
