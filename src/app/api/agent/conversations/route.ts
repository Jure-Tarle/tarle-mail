import { getEnv } from "@/lib/cloudflare";
import { getCurrentUser } from "@/lib/auth/cookies";
import { agentConversationList } from "@/lib/agent/route-handlers";

export async function GET(request: Request) {
	const env = getEnv();
	const user = await getCurrentUser(env, request);
	if (!user) return Response.json({ error: "Unauthorized" }, { status: 401 });
	return agentConversationList(env, user, new URL(request.url).searchParams.get("mailboxId"));
}
