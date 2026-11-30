import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { getEnv } from "@/lib/cloudflare";
import type { DomainAdminContext } from "./admin-context";

/**
 * Authenticates a `/api/v1/admin/*` domain request: device key plus a live admin token for `admin:domains`
 * (B2). Returns the context for the shared handlers, or the 401/403 response to return as is.
 */
export async function authenticateDomainAdmin(request: Request): Promise<DomainAdminContext | Response> {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "admin:domains");
	if (auth instanceof Response) return auth;
	return { env, user: auth.user, request, native: true };
}
