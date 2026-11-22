import { NextResponse } from "next/server";
import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { verifySecondFactor } from "@/lib/auth/mfa";
import { verifyPassword } from "@/lib/auth/password";
import { allowLoginAttempt } from "@/lib/auth/rate-limit";
import { createStepUpGrant, StaleStepUpProofError } from "@/lib/auth/webauthn/grants";
import type { StepUpAction } from "@/lib/auth/webauthn/step-up-types";
import { readJsonBody } from "@/lib/http/request";
import { passkeyStepUpSchema } from "@/lib/validators";

/** The only step-up actions the native apps may mint: both are user administration. */
const NATIVE_STEP_UP_ACTIONS: readonly StepUpAction[] = ["admin.password_reset", "admin.recovery_link"];

function fail(error: string, status: number, headers: Record<string, string> = {}) {
	return NextResponse.json({ error }, { status, headers: { "Cache-Control": "no-store", ...headers } });
}

/**
 * Native counterpart of `POST /api/auth/step-up`: re-authenticates for one named admin change and
 * returns a `stepUpToken` bound to the device key instead of a session. Needs a valid admin token
 * (`admin:users`). The `/api/v1` routes that spend it pass `keyId` to `consumeStepUpGrant`.
 */
export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "admin:users");
	if (auth instanceof Response) return auth;
	const { user, key } = auth;
	if (!(await allowLoginAttempt(env, request))) return fail("rate_limited", 429, { "Retry-After": "60" });
	const parsed = passkeyStepUpSchema.safeParse(await readJsonBody(request, 16 * 1024).catch(() => null));
	if (!parsed.success) return fail("invalid_request", 400);
	const { action, targetUserId } = parsed.data;
	if (!NATIVE_STEP_UP_ACTIONS.includes(action)) return fail("invalid_request", 400);
	if (!verifyPassword(parsed.data.password, user.passwordHash)) return fail("password_incorrect", 400);
	if (user.requireSecondFactor) {
		if (!parsed.data.code) return fail("verification_required", 401);
		if (!(await verifySecondFactor(env, user, parsed.data.code))) return fail("code_mismatch", 401);
	}
	try {
		return NextResponse.json(
			{ stepUpToken: await createStepUpGrant(env, { userId: user.id, keyId: key.keyId, action, targetUserId, expectedActorSecurityVersion: user.securityVersion }) },
			{ headers: { "Cache-Control": "no-store" } },
		);
	} catch (error) {
		if (error instanceof StaleStepUpProofError) return fail("verification_required", 409);
		return fail("invalid_request", 400);
	}
}
