import { getEnv } from "@/lib/cloudflare";
import { authorizationServerMetadata, publicOrigin } from "@/lib/mcp/oauth";
import { oauthJson, oauthPreflight } from "@/lib/mcp/oauth-http";

/** RFC 8414 authorization server metadata for MCP sign-in. */
export function GET(request: Request) {
	return oauthJson(authorizationServerMetadata(publicOrigin(getEnv(), request)));
}
export const OPTIONS = oauthPreflight;
export const dynamic = "force-dynamic";
