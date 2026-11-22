import { NextResponse } from "next/server";
import { authenticateApiRequest, hasScope } from "@/lib/api/key-auth";
import type { ApiAuthResult } from "@/lib/api/key-auth-types";
import { verifyNativeAdminToken } from "@/lib/api/native-admin-token";
import type { NativeScope } from "@/lib/api/scopes";

/** Native routes also check plain `jmap`, which every device key carries. */
export type RequiredScope = NativeScope | "jmap";

export const ADMIN_TOKEN_HEADER = "X-Tarle-Admin-Token";

export type NativeAuth = {
	user: ApiAuthResult["user"];
	key: ApiAuthResult;
	/** Mailboxes the key is limited to, or null when it has no mailbox restriction. Callers must apply it. */
	mailboxIds: string[] | null;
};

/** Checks the short-lived admin token a native app sends for `admin:*` scopes. */
export type AdminTokenVerifier = (env: CloudflareEnv, token: string, context: { userId: string; keyId: string; scope: NativeScope }) => Promise<boolean>;

/** Rejects every token: a verifier for tests that need `admin:*` routes closed. */
export const rejectAdminToken: AdminTokenVerifier = async () => false;

/**
 * Authenticate a native app request on a `/api/v1` route. Returns the user, the key and the
 * key's mailbox restriction, or a 401/403 JSON response to return as is. Revoked keys and
 * disabled or deleted accounts do not resolve, so they get 401. `admin:*` scopes are never on
 * the key: they need a device key, the admin role and a valid admin token (B2) for that scope.
 */
export async function authenticateNativeRequest(
	env: CloudflareEnv,
	request: Request,
	scope: RequiredScope,
	verifyAdminToken: AdminTokenVerifier = verifyNativeAdminToken,
): Promise<NativeAuth | NextResponse> {
	const key = await authenticateApiRequest(env, request);
	if (!key || key.user.disabled) return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
	if (scope === "jmap" || !scope.startsWith("admin:")) {
		if (!hasScope(key.scopes, scope)) return NextResponse.json({ error: "Forbidden" }, { status: 403 });
	} else {
		if (key.keyKind !== "device" || key.user.role !== "admin") return NextResponse.json({ error: "Forbidden" }, { status: 403 });
		const token = request.headers.get(ADMIN_TOKEN_HEADER)?.trim();
		if (!token) return NextResponse.json({ error: "Admin token required" }, { status: 403 });
		if (!(await verifyAdminToken(env, token, { userId: key.userId, keyId: key.keyId, scope }))) {
			return NextResponse.json({ error: "Invalid admin token" }, { status: 403 });
		}
	}
	return { user: key.user, key, mailboxIds: key.mailboxIds };
}
