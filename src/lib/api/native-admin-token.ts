import { and, eq, isNull, lt, gt } from "drizzle-orm";
import { getDb } from "@/db";
import { nativeAdminTokens, users } from "@/db/schema";
import { parseScopes } from "@/lib/api-keys";
import type { AdminTokenVerifier } from "@/lib/api/native-auth";
import type { NativeScope } from "@/lib/api/scopes";
import { canManageDomains, canManageUsers, isPrimaryAdmin } from "@/lib/auth/admin";
import { hashSessionToken } from "@/lib/auth/session";
import { newId } from "@/lib/ids";

/** How long an admin token lives. The app asks for password and code again after this. */
export const ADMIN_TOKEN_HOURS = 12;

type AdminScopeUser = Parameters<typeof canManageUsers>[0] & Parameters<typeof canManageDomains>[0];

/** The `admin:*` scopes a user's role entitles them to right now (spec section 3). */
export function adminScopesFor(user: AdminScopeUser): NativeScope[] {
	return [
		...(canManageUsers(user) ? (["admin:users"] as const) : []),
		...(canManageDomains(user) ? (["admin:domains"] as const) : []),
		...(isPrimaryAdmin(user) ? (["admin:system"] as const) : []),
	];
}

function newAdminToken(): string {
	const bytes = crypto.getRandomValues(new Uint8Array(32));
	return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/**
 * Issues a token for one device key and returns the plain value once; only its hash is stored. A key
 * has one live token: issuing a new one revokes the previous.
 */
export async function issueNativeAdminToken(
	env: CloudflareEnv,
	input: { userId: string; keyId: string; scopes: NativeScope[]; securityVersion: number },
): Promise<{ adminToken: string; scopes: NativeScope[]; expiresAt: Date }> {
	const db = getDb(env);
	const now = new Date();
	const adminToken = newAdminToken();
	const expiresAt = new Date(now.getTime() + ADMIN_TOKEN_HOURS * 3_600_000);
	await db
		.update(nativeAdminTokens)
		.set({ revokedAt: now })
		.where(and(eq(nativeAdminTokens.apiKeyId, input.keyId), isNull(nativeAdminTokens.revokedAt)));
	await db.insert(nativeAdminTokens).values({
		id: newId(),
		tokenHash: await hashSessionToken(adminToken),
		userId: input.userId,
		apiKeyId: input.keyId,
		scopes: JSON.stringify(input.scopes),
		securityVersion: input.securityVersion,
		createdAt: now,
		expiresAt,
	});
	// Expired tokens can never verify again; dropping them keeps the table small.
	await db.delete(nativeAdminTokens).where(lt(nativeAdminTokens.expiresAt, now));
	return { adminToken, scopes: input.scopes, expiresAt };
}

/** Revokes one token of the key, or every live token of the key when none is given. */
export async function revokeNativeAdminTokens(env: CloudflareEnv, input: { keyId: string; token?: string }): Promise<void> {
	const tokenHash = input.token ? await hashSessionToken(input.token) : null;
	await getDb(env)
		.update(nativeAdminTokens)
		.set({ revokedAt: new Date() })
		.where(
			and(
				eq(nativeAdminTokens.apiKeyId, input.keyId),
				isNull(nativeAdminTokens.revokedAt),
				tokenHash ? eq(nativeAdminTokens.tokenHash, tokenHash) : undefined,
			),
		);
}

/**
 * The default `AdminTokenVerifier`. The token must exist, be neither revoked nor expired, belong to this
 * very key and user, carry the scope, and have been issued under the user's current security version.
 * The account must still be an enabled admin whose role entitles it to the scope now, so a demotion
 * takes effect on the next request. Deleting the key removes its tokens (cascade).
 */
export const verifyNativeAdminToken: AdminTokenVerifier = async (env, token, { userId, keyId, scope }) => {
	const db = getDb(env);
	const [row] = await db
		.select({ scopes: nativeAdminTokens.scopes, securityVersion: nativeAdminTokens.securityVersion })
		.from(nativeAdminTokens)
		.where(
			and(
				eq(nativeAdminTokens.tokenHash, await hashSessionToken(token)),
				eq(nativeAdminTokens.apiKeyId, keyId),
				eq(nativeAdminTokens.userId, userId),
				isNull(nativeAdminTokens.revokedAt),
				gt(nativeAdminTokens.expiresAt, new Date()),
			),
		)
		.limit(1);
	if (!row || !parseScopes(row.scopes).includes(scope)) return false;
	const [user] = await db.select().from(users).where(eq(users.id, userId)).limit(1);
	if (!user || user.role !== "admin" || user.disabled || user.deletedAt) return false;
	return user.securityVersion === row.securityVersion && adminScopesFor(user).includes(scope);
};
