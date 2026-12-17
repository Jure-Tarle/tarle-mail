import { OAuthError } from "./oauth";

/**
 * CORS for the OAuth metadata, registration and token endpoints. They carry no cookies and accept no
 * session, so any origin may call them; browser-based MCP clients need that.
 */
export const OAUTH_CORS_HEADERS = {
	"Access-Control-Allow-Origin": "*",
	"Access-Control-Allow-Methods": "GET, POST, OPTIONS",
	"Access-Control-Allow-Headers": "Content-Type, Authorization, MCP-Protocol-Version",
	"Access-Control-Max-Age": "86400",
};

export function oauthJson(body: unknown, status = 200): Response {
	return Response.json(body, { status, headers: { ...OAUTH_CORS_HEADERS, "Cache-Control": "no-store" } });
}

export function oauthErrorResponse(error: unknown): Response {
	if (error instanceof OAuthError) return oauthJson({ error: error.code, error_description: error.description }, error.status);
	return oauthJson({ error: "server_error", error_description: "Something went wrong." }, 500);
}

export function oauthPreflight(): Response {
	return new Response(null, { status: 204, headers: OAUTH_CORS_HEADERS });
}
