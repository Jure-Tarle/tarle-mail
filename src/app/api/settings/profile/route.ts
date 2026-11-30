import { getEnv } from "@/lib/cloudflare";
import { requireUser } from "@/lib/auth/cookies";
import { updateProfile } from "@/lib/settings/user-settings";

export async function PATCH(request: Request) {
	const env = getEnv();
	const user = await requireUser(env, request);
	return updateProfile(env, user, request);
}
