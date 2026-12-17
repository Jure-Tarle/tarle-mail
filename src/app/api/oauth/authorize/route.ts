import { z } from "zod";
import { getDb } from "@/db";
import { getCurrentUser } from "@/lib/auth/cookies";
import { hasValidSessionMutationOrigin } from "@/lib/auth/origin";
import { getEnv } from "@/lib/cloudflare";
import { approveAuthorization, denialRedirect, errorRedirect, OAuthError, publicOrigin, validateAuthorizeRequest } from "@/lib/mcp/oauth";

const decisionSchema = z.object({
	params: z.record(z.string(), z.string().max(2048)),
	decision: z.enum(["allow", "deny"]),
	scopes: z.array(z.string().max(64)).max(16).default([]),
	mailboxIds: z.array(z.string().min(1).max(64)).max(30).default([]),
});

/**
 * The consent screen's answer. Needs the signed-in session (cookie) from a same-origin page: a client
 * cannot approve itself. Returns the URL to send the browser back to the client with.
 */
export async function POST(request: Request) {
	const env = getEnv();
	const user = await getCurrentUser(env, request);
	if (!user) return Response.json({ error: "Unauthorized" }, { status: 401 });
	if (request.headers.get("Authorization") || !hasValidSessionMutationOrigin(request)) return Response.json({ error: "Invalid origin" }, { status: 403 });
	const parsed = decisionSchema.safeParse(await request.json().catch(() => null));
	if (!parsed.success) return Response.json({ error: "Invalid request" }, { status: 400 });
	const db = getDb(env);
	try {
		const authorize = await validateAuthorizeRequest(db, parsed.data.params, publicOrigin(env, request));
		if (parsed.data.decision === "deny") return Response.json({ redirect: denialRedirect(authorize) });
		return Response.json({ redirect: await approveAuthorization(db, user, authorize, { scopes: parsed.data.scopes, mailboxIds: parsed.data.mailboxIds }) });
	} catch (error) {
		if (!(error instanceof OAuthError)) throw error;
		// Only request errors found after the client and redirect URI checked out carry a redirect; the
		// user's own choices (no permission, no mailbox) are shown on the consent screen instead.
		const redirect = errorRedirect(error);
		if (redirect) return Response.json({ redirect });
		return Response.json({ error: error.description }, { status: error.status });
	}
}
