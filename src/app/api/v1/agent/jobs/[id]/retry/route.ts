import { getEnv } from "@/lib/cloudflare";
import { authenticateAgentRequest } from "@/lib/api/native-agent-auth";
import { agentJobRetry } from "@/lib/agent/route-handlers";

type Params = { params: Promise<{ id: string }> };

/** Same as `POST /api/agent/jobs/[id]/retry`. */
export async function POST(request: Request, { params }: Params) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentJobRetry(env, auth.user, (await params).id);
}
