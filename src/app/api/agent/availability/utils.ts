import { getEnv } from "@/lib/cloudflare";
import { getCurrentUser } from "@/lib/auth/cookies";
import { agentAvailability } from "@/lib/agent/route-handlers";

export async function GET(request: Request) {
	const env = getEnv();
	if (!await getCurrentUser(env, request)) return Response.json({ error: "Unauthorized" }, { status: 401 });
	return agentAvailability(env);
}
