import { getEnv } from "@/lib/cloudflare";
import { authenticateAgentRequest } from "@/lib/api/native-agent-auth";
import { agentChat } from "@/lib/agent/route-handlers";

/** Same as `POST /api/agent/chat`: an NDJSON stream of assistant events with the `X-Conversation-Id` header. */
export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentChat(env, auth.user, request);
}
