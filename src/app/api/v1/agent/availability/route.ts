import { getEnv } from "@/lib/cloudflare";
import { authenticateAgentRequest } from "@/lib/api/native-agent-auth";
import { agentAvailability } from "@/lib/agent/route-handlers";

/** Same as `GET /api/agent/availability`. */
export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentAvailability(env);
}
