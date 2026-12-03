import { getEnv } from "@/lib/cloudflare";
import { authenticateAgentRequest } from "@/lib/api/native-agent-auth";
import { agentConversationDelete, agentConversationHistory } from "@/lib/agent/route-handlers";

type Params = { params: Promise<{ id: string }> };

/** Same as `GET /api/agent/conversations/[id]?mailboxId=`. */
export async function GET(request: Request, { params }: Params) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentConversationHistory(env, auth.user, (await params).id, new URL(request.url).searchParams.get("mailboxId"));
}

/** Same as `DELETE /api/agent/conversations/[id]`. */
export async function DELETE(request: Request, { params }: Params) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentConversationDelete(env, auth.user, (await params).id);
}
