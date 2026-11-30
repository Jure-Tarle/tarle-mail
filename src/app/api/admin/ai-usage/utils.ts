import { getEnv } from "@/lib/cloudflare";
import { getAiUsage } from "@/lib/admin-system/usage";
import { requireSessionUser } from "@/lib/api/auth";
import { isPrimaryAdmin } from "@/lib/auth/admin";

export async function GET(request: Request) {
	const env = getEnv();
	const session = await requireSessionUser(env, request);
	if (session.error) return session.error;
	if (!isPrimaryAdmin(session.user)) return Response.json({ error: "Forbidden" }, { status: 403 });
	return getAiUsage(env, request, session.user.timeZone);
}
