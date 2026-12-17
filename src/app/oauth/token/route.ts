import { getDb } from "@/db";
import { allowAgentRequest } from "@/lib/agent/rate-limit";
import { getEnv } from "@/lib/cloudflare";
import { exchangeCode, OAuthError, refreshTokens } from "@/lib/mcp/oauth";
import { oauthErrorResponse, oauthJson, oauthPreflight } from "@/lib/mcp/oauth-http";

/** Token endpoint: authorization code with PKCE, and refresh token rotation. Public clients only. */
export async function POST(request: Request) {
	const env = getEnv();
	const address = request.headers.get("CF-Connecting-IP") ?? "unknown";
	if (!(await allowAgentRequest(env, `oauth-token:${address}`))) return oauthJson({ error: "slow_down", error_description: "Too many requests." }, 429);
	try {
		if (!(request.headers.get("Content-Type") ?? "").includes("application/x-www-form-urlencoded")) throw new OAuthError("invalid_request", "Send the token request as application/x-www-form-urlencoded.");
		const form = new URLSearchParams(await request.text());
		const db = getDb(env);
		const grantType = form.get("grant_type");
		if (grantType === "authorization_code") {
			return oauthJson(await exchangeCode(db, { code: form.get("code"), clientId: form.get("client_id"), redirectUri: form.get("redirect_uri"), codeVerifier: form.get("code_verifier") }));
		}
		if (grantType === "refresh_token") return oauthJson(await refreshTokens(db, { refreshToken: form.get("refresh_token"), clientId: form.get("client_id") }));
		throw new OAuthError("unsupported_grant_type", "Use authorization_code or refresh_token.");
	} catch (error) {
		return oauthErrorResponse(error);
	}
}
export const OPTIONS = oauthPreflight;
export const dynamic = "force-dynamic";
