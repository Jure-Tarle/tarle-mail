import { getEnv } from "@/lib/cloudflare";
import { authenticateAgentRequest } from "@/lib/api/native-agent-auth";
import { agentConfirmAction } from "@/lib/agent/route-handlers";

/** Same as `POST /api/agent/actions/confirm`: `{ toolMessageId }` runs an action the user approved. */
export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentConfirmAction(env, auth.user, request);
}
