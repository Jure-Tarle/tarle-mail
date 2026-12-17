import { getDb } from "@/db";
import { allowOAuthRegistration } from "@/lib/auth/rate-limit";
import { getEnv } from "@/lib/cloudflare";
import { registerClient } from "@/lib/mcp/oauth";
import { oauthErrorResponse, oauthJson, oauthPreflight } from "@/lib/mcp/oauth-http";

/** RFC 7591 dynamic client registration for MCP clients. Registering grants nothing until a user consents. */
export async function POST(request: Request) {
	const env = getEnv();
	if (!(await allowOAuthRegistration(env, request))) return oauthJson({ error: "slow_down", error_description: "Too many registrations." }, 429);
	try {
		const client = await registerClient(getDb(env), await request.json().catch(() => null));
		return oauthJson({
			client_id: client.id,
			client_id_issued_at: client.createdAt,
			client_name: client.name,
			redirect_uris: client.redirectUris,
			grant_types: ["authorization_code", "refresh_token"],
			response_types: ["code"],
			token_endpoint_auth_method: "none",
		}, 201);
	} catch (error) {
		return oauthErrorResponse(error);
	}
}
export const OPTIONS = oauthPreflight;
export const dynamic = "force-dynamic";
