import { getEnv } from "@/lib/cloudflare";
import { authenticateAgentRequest } from "@/lib/api/native-agent-auth";
import { agentGetSettings, agentPutSettings } from "@/lib/agent/route-handlers";

/** Same as `GET /api/agent/settings?mailboxId=`. */
export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentGetSettings(env, auth.user, new URL(request.url).searchParams.get("mailboxId"));
}

/** Same as `PUT /api/agent/settings`. */
export async function PUT(request: Request) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentPutSettings(env, auth.user, await request.json().catch(() => null));
}
