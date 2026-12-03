import { getEnv } from "@/lib/cloudflare";
import { authenticateAgentRequest } from "@/lib/api/native-agent-auth";
import { agentTranscribe } from "@/lib/agent/route-handlers";

/** Same as `POST /api/agent/transcribe?language=`: the body is raw WAV audio, at most 8 MB. */
export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentTranscribe(env, auth.user, request);
}
