import { getEnv } from "@/lib/cloudflare";
import { protectedResourceMetadata, publicOrigin } from "@/lib/mcp/oauth";
import { oauthJson, oauthPreflight } from "@/lib/mcp/oauth-http";

/** RFC 9728 metadata for the MCP endpoint: where to sign in. */
export function GET(request: Request) {
	return oauthJson(protectedResourceMetadata(publicOrigin(getEnv(), request)));
}
export const OPTIONS = oauthPreflight;
export const dynamic = "force-dynamic";
