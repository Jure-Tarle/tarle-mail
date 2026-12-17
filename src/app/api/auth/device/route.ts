import { NextResponse } from "next/server";
import { eq } from "drizzle-orm";
import { getEnv } from "@/lib/cloudflare";
import { getDb } from "@/db";
import { users } from "@/db/schema";
import { verifyPassword } from "@/lib/auth/password";
import { deviceLoginSchema } from "@/lib/validators";
import { allowDeviceAccountAttempt, allowDeviceLoginAttempt } from "@/lib/auth/rate-limit";
import { readJsonBody } from "@/lib/http/request";
import { RequestBodyTooLargeError } from "@/lib/http/errors";
import { recordAuthActivity } from "@/lib/auth/activity";
import { consumeLoginChallenge, countOpenLoginChallenges, createLoginChallenge, getLoginChallengeUserId } from "@/lib/auth/login-challenge";
import { verifySecondFactor } from "@/lib/auth/mfa";
import { countUnusedRecoveryCodes } from "@/lib/auth/recovery-codes";
import { createDeviceKey, grantDeviceScopes, revokeDeviceKey } from "@/lib/auth/device-keys";
import { authenticateApiRequest } from "@/lib/api/key-auth";

const MAX_OPEN_CHALLENGES = 3;
/** A real bcrypt hash of a random string, compared against when the address is unknown. */
const TIMING_DUMMY_HASH = "$2b$12$9YqlFuhDX93KaL.Inzt5GufVlUyPOm9qu4VKq4psWacGTCQeA1U8C";

function json(body: unknown, status = 200, headers: Record<string, string> = {}) {
	return NextResponse.json(body, { status, headers: { "Cache-Control": "no-store", ...headers } });
}

/**
 * Mobile sign-in with the account password. Answers with a device key (shown
 * under Settings → Devices, revocable) instead of a session. The key is `jmap`-scoped,
 * plus the non-admin scopes the app asks for in `scopes` (see `grantDeviceScopes`);
 * the response lists what was granted. With MFA on, the first call returns
 * `{ mfaRequired, challengeToken }` and a second call with
 * `{ challengeToken, code, deviceName, scopes }` finishes. The challenge does not
 * store scopes, so the app sends them again in that second call.
 */
export async function POST(request: Request) {
	const env = getEnv();
	let body: unknown;
	try {
		body = await readJsonBody(request, 16 * 1024);
	} catch (error) {
		return json({ error: "Invalid sign-in request" }, error instanceof RequestBodyTooLargeError ? 413 : 400);
	}
	const parsed = deviceLoginSchema.safeParse(body);
	if (!parsed.success) return json({ error: "Invalid sign-in request" }, 400);
	if (!(await allowDeviceLoginAttempt(env, request))) {
		return json({ error: "Too many sign-in attempts. Try again shortly." }, 429, { "Retry-After": "60" });
	}

	const db = getDb(env);
	const tooMany = () => json({ error: "Too many sign-in attempts. Try again shortly." }, 429, { "Retry-After": "60" });
	let userId: string;
	if ("password" in parsed.data) {
		if (!(await allowDeviceAccountAttempt(env, parsed.data.email))) return tooMany();
		const [user] = await db.select().from(users).where(eq(users.email, parsed.data.email)).limit(1);
		// An unknown address costs the same bcrypt round as a known one, so timing does not reveal accounts.
		const passwordOk = verifyPassword(parsed.data.password, user?.passwordHash ?? TIMING_DUMMY_HASH);
		if (!user || !passwordOk) return json({ error: "Invalid credentials" }, 401);
		if (user.disabled || user.deletedAt) return json({ error: "Account disabled" }, 403);
		if (user.requireSecondFactor) {
			// The app can only finish with TOTP or a recovery code. Without one of
			// those, point the user at an app password rather than issuing a key
			// after the password alone.
			const codesAvailable = user.totpEnabled && (await countUnusedRecoveryCodes(env, user.id)) > 0;
			if (!(user.totpEnabled && user.totpSecret) && !codesAvailable) {
				return json({ error: "This account requires a passkey. Create an app password in the web app instead." }, 403);
			}
			// Each open challenge allows one code guess, so only a few may be open at once.
			if ((await countOpenLoginChallenges(env, user.id)) >= MAX_OPEN_CHALLENGES) return tooMany();
			return json({ ok: true, mfaRequired: true, challengeToken: await createLoginChallenge(env, user.id) });
		}
		userId = user.id;
	} else {
		const challengeUserId = await getLoginChallengeUserId(env, parsed.data.challengeToken);
		if (!challengeUserId) return json({ error: "This sign-in attempt has expired. Start again." }, 401);
		if (!(await allowDeviceAccountAttempt(env, `user:${challengeUserId}`))) return tooMany();
		const [user] = await db.select().from(users).where(eq(users.id, challengeUserId)).limit(1);
		if (!user || user.disabled || user.deletedAt) return json({ error: "Account disabled" }, 403);
		if (!(await verifySecondFactor(env, user, parsed.data.code))) {
			// One guess per challenge: a wrong code ends it, and the app starts over with the password.
			await consumeLoginChallenge(env, parsed.data.challengeToken);
			return json({ error: "That code did not match. Start again." }, 401);
		}
		if (!(await consumeLoginChallenge(env, parsed.data.challengeToken))) {
			return json({ error: "This sign-in attempt has expired. Start again." }, 401);
		}
		userId = user.id;
	}

	const [user] = await db.select({ email: users.email, driveEnabled: users.driveEnabled }).from(users).where(eq(users.id, userId)).limit(1);
	const scopes = grantDeviceScopes(parsed.data.scopes, !!user?.driveEnabled);
	const device = await createDeviceKey(env, userId, parsed.data.deviceName, scopes);
	await recordAuthActivity(env, { action: "auth.device_login", userId, request });
	const origin = env.APP_URL?.trim().replace(/\/+$/, "") || new URL(request.url).origin;
	return json({ ok: true, key: device.key, keyId: device.id, email: user?.email, scopes, sessionUrl: `${origin}/jmap/session` });
}

/** Signing out in the app: the device key revokes itself (and its push registration). */
export async function DELETE(request: Request) {
	const env = getEnv();
	const auth = await authenticateApiRequest(env, request);
	if (!auth || auth.keyKind !== "device") return json({ error: "Unauthorized" }, 401);
	await revokeDeviceKey(env, auth.userId, auth.keyId);
	return json({ ok: true });
}
