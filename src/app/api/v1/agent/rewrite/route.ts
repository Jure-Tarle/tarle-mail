import { getEnv } from "@/lib/cloudflare";
import { authenticateAgentRequest } from "@/lib/api/native-agent-auth";
import { agentRewrite } from "@/lib/agent/route-handlers";
import { readJsonBody } from "@/lib/http/request";

/**
 * Rewrites a passage of a mail being written: `{ mailboxId, text, action, language? }` answers `{ text }`. Native
 * only for now (the web composer has no rewrite menu). Needs send permission in the mailbox.
 */
export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentRewrite(env, auth.user, await readJsonBody(request, 40_000).catch(() => null));
}
