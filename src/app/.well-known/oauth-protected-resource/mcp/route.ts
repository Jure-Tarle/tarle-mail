import { getEnv } from "@/lib/cloudflare";
import { protectedResourceMetadata, publicOrigin } from "@/lib/mcp/oauth";
import { oauthJson, oauthPreflight } from "@/lib/mcp/oauth-http";

/** The same metadata at the resource path (RFC 9728 §3.1: /.well-known/oauth-protected-resource/mcp). */
export function GET(request: Request) {
	return oauthJson(protectedResourceMetadata(publicOrigin(getEnv(), request)));
}
export const OPTIONS = oauthPreflight;
export const dynamic = "force-dynamic";
