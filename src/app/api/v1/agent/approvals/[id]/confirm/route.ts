import { getEnv } from "@/lib/cloudflare";
import { authenticateAgentRequest } from "@/lib/api/native-agent-auth";
import { agentConfirmApproval } from "@/lib/agent/route-handlers";

type Params = { params: Promise<{ id: string }> };

/** Same as `POST /api/agent/approvals/[id]/confirm`: sends (or schedules) the reviewed snapshot. */
export async function POST(request: Request, { params }: Params) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentConfirmApproval(env, auth.user, (await params).id, new URL(request.url).origin);
}
