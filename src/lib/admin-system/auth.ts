import { NextResponse } from "next/server";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { isPrimaryAdmin } from "@/lib/auth/admin";
import { getEnv } from "@/lib/cloudflare";
import type { users } from "@/db/schema";

/**
 * Auth for `/api/v1/admin/system/**`: a device key plus a live admin token for `admin:system`, and the
 * same `isPrimaryAdmin` check the web routes make. Returns the caller, or the 401/403 response to return.
 */
export async function authorizeAdminSystem(request: Request): Promise<{ env: CloudflareEnv; user: typeof users.$inferSelect } | Response> {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "admin:system");
	if (auth instanceof Response) return auth;
	if (!isPrimaryAdmin(auth.user)) return NextResponse.json({ error: "Forbidden" }, { status: 403 });
	return { env, user: auth.user };
}
