import { getEnv } from "@/lib/cloudflare";
import { authenticateAgentRequest } from "@/lib/api/native-agent-auth";
import { agentCompose } from "@/lib/agent/route-handlers";
import { readJsonBody } from "@/lib/http/request";

/**
 * Writes or revises the body of the mail being written from a typed or dictated instruction:
 * `{ mailboxId, mode: "write" | "revise", instruction, body?, subject?, context? }` answers `{ subject, body }`.
 * The native twin of `/api/agent/compose`. Needs send permission in the mailbox.
 */
export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateAgentRequest(env, request);
	if (auth instanceof Response) return auth;
	return agentCompose(env, auth.user, await readJsonBody(request, 64_000).catch(() => null));
}
