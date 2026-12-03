import { getEnv } from "@/lib/cloudflare";
import { authenticateAgentRequest } from "@/lib/api/native-agent-auth";
import { agentCreateApproval } from "@/lib/agent/route-handlers";

/** Same as `POST /api/agent/approvals`: `{ draftId, expectedRevision }` freezes an AI draft for review. */
export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentCreateApproval(env, auth.user, request);
}
