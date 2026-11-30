import { NextResponse } from "next/server";
import { z } from "zod";
import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest, ADMIN_TOKEN_HEADER } from "@/lib/api/native-auth";
import { adminScopesFor, issueNativeAdminToken, revokeNativeAdminTokens } from "@/lib/api/native-admin-token";
import { recordAuthActivity } from "@/lib/auth/activity";
import { verifySecondFactor } from "@/lib/auth/mfa";
import { hasPasswordHash, verifyPassword } from "@/lib/auth/password";
import { allowLoginAttempt } from "@/lib/auth/rate-limit";
import { readJsonBody } from "@/lib/http/request";

const adminSessionSchema = z.object({
	password: z.string().min(1).max(128),
	code: z.string().trim().min(6).max(32).optional(),
});

function fail(error: string, status: number, headers: Record<string, string> = {}) {
	return NextResponse.json({ error }, { status, headers: { "Cache-Control": "no-store", ...headers } });
}

/**
 * Trades password and a TOTP or recovery code for a 12-hour admin token bound to the calling device
 * key. The code is required even when the account's second-step policy is off, and an account without
 * TOTP gets no native admin access. The token carries only the admin scopes the role entitles it to.
 */
export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "jmap");
	if (auth instanceof Response) return auth;
	const { user, key } = auth;
	if (key.keyKind !== "device") return fail("device_key_required", 403);
	if (user.role !== "admin") return fail("admin_required", 403);
	if (!(await allowLoginAttempt(env, request))) return fail("rate_limited", 429, { "Retry-After": "60" });
	const parsed = adminSessionSchema.safeParse(await readJsonBody(request, 16 * 1024).catch(() => null));
	if (!parsed.success) return fail("invalid_request", 400);
	if (!hasPasswordHash(user.passwordHash)) return fail("passkey_only", 403);
	if (!user.totpEnabled || !user.totpSecret) return fail("totp_required", 403);
	// Checked before the second factor so an admin without manage rights does not spend a recovery code.
	const scopes = adminScopesFor(user);
	if (scopes.length === 0) return fail("no_admin_scopes", 403);
	if (!verifyPassword(parsed.data.password, user.passwordHash)) return fail("password_incorrect", 400);
	if (!parsed.data.code) return fail("verification_required", 401);
	if (!(await verifySecondFactor(env, user, parsed.data.code))) return fail("code_mismatch", 401);
	const token = await issueNativeAdminToken(env, { userId: user.id, keyId: key.keyId, scopes, securityVersion: user.securityVersion });
	await recordAuthActivity(env, { action: "auth.admin_session", userId: user.id, request });
	return NextResponse.json(
		{ adminToken: token.adminToken, scopes: token.scopes, expiresAt: token.expiresAt.toISOString() },
		{ headers: { "Cache-Control": "no-store" } },
	);
}

/** Ends admin access on this device: the token in `X-Tarle-Admin-Token`, or every live token of the key without the header. */
export async function DELETE(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "jmap");
	if (auth instanceof Response) return auth;
	await revokeNativeAdminTokens(env, { keyId: auth.key.keyId, token: request.headers.get(ADMIN_TOKEN_HEADER)?.trim() || undefined });
	await recordAuthActivity(env, { action: "auth.admin_session_revoked", userId: auth.user.id, request });
	return NextResponse.json({ ok: true }, { headers: { "Cache-Control": "no-store" } });
}
