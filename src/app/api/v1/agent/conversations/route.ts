import { getEnv } from "@/lib/cloudflare";
import { authenticateAgentRequest } from "@/lib/api/native-agent-auth";
import { agentConversationList } from "@/lib/agent/route-handlers";

/** Same as `GET /api/agent/conversations?mailboxId=`. */
export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentConversationList(env, auth.user, new URL(request.url).searchParams.get("mailboxId"));
}
