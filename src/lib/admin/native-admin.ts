import { NextResponse } from "next/server";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { teamAdminError, teamSharingAdminError } from "./team-access";
import type { AdminActor } from "./accounts";

/** Which licence gate the matching web route applies after authentication. */
export type AdminLicenseGate = "none" | "accounts" | "sharing";

/**
 * Authentication for `/api/v1/admin/accounts/**` and `/api/v1/admin/mailboxes/**`: a device key plus
 * a valid admin token for `admin:users` (B0/B2), then the same licence gate as the web route. The
 * handlers apply the web permission helpers (`canManageUsers`, `isPrimaryAdmin`, `canManage`, ...)
 * to the user as stored right now, so a demotion works on the next request. A key limited to
 * mailboxes cannot administer: it must never reach more than it sees through JMAP.
 */
export async function authenticateNativeAdmin(
	env: CloudflareEnv,
	request: Request,
	gate: AdminLicenseGate,
): Promise<{ user: AdminActor; keyId: string } | NextResponse> {
	const auth = await authenticateNativeRequest(env, request, "admin:users");
	if (auth instanceof Response) return auth;
	if (auth.mailboxIds) return NextResponse.json({ error: "Forbidden" }, { status: 403 });
	const error = gate === "accounts" ? await teamAdminError(env, auth.user)
		: gate === "sharing" ? await teamSharingAdminError(env, auth.user)
		: null;
	return error ?? { user: auth.user, keyId: auth.key.keyId };
}
