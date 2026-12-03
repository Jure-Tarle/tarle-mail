import { getEnv } from "@/lib/cloudflare";
import { authenticateAgentRequest } from "@/lib/api/native-agent-auth";
import { agentGetApproval } from "@/lib/agent/route-handlers";

type Params = { params: Promise<{ id: string }> };

/** Same as `GET /api/agent/approvals/[id]`. */
export async function GET(request: Request, { params }: Params) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentGetApproval(env, auth.user, (await params).id);
}
