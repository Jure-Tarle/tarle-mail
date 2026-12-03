import { and, desc, eq } from "drizzle-orm";
import { getDb } from "@/db";
import { apiKeys, pushDevices } from "@/db/schema";
import { generateApiKey, parseScopes, scopesToJson } from "@/lib/api-keys";
import { newId } from "@/lib/ids";

/** Non-admin scopes a native app may ask for on top of `jmap`. `drive` is added separately because it depends on the account. */
const REQUESTABLE_DEVICE_SCOPES = ["mail:extras", "settings", "contacts", "agent"] as const;

/**
 * `jmap` plus the requested scopes the server allows: the non-admin extras, and `drive` only when the
 * account has Drive on. Anything else, including every `admin:*` scope, is dropped. No request means `["jmap"]`.
 */
export function grantDeviceScopes(requested: readonly string[] | undefined, driveEnabled: boolean): string[] {
	const asked = new Set(requested ?? []);
	return ["jmap", ...REQUESTABLE_DEVICE_SCOPES.filter((scope) => asked.has(scope)), ...(driveEnabled && asked.has("drive") ? ["drive"] : [])];
}

/**
 * Device keys: what a mobile app receives from `/api/auth/device`. Each is an
 * API key named after the device with the scopes from `grantDeviceScopes`
 * (always `jmap`), and no mailbox restriction (access follows `mailbox_access`
 * live). They never carry admin scopes and are revoked with the user's sessions.
 */
export async function createDeviceKey(env: CloudflareEnv, userId: string, deviceName: string, scopes: string[] = ["jmap"]): Promise<{ id: string; key: string }> {
	const { fullKey, prefix, hash, sha256 } = await generateApiKey();
	const id = newId("key");
	await getDb(env).insert(apiKeys).values({
		id,
		kind: "device",
		userId,
		name: deviceName.slice(0, 100),
		prefix,
		keyHash: hash,
		keySha256: sha256,
		scopes: scopesToJson(scopes),
		mailboxScopeEnabled: false,
	});
	return { id, key: fullKey };
}

export async function listDeviceKeys(env: CloudflareEnv, userId: string) {
	const db = getDb(env);
	const keys = await db
		.select({ id: apiKeys.id, name: apiKeys.name, scopes: apiKeys.scopes, createdAt: apiKeys.createdAt, lastUsedAt: apiKeys.lastUsedAt })
		.from(apiKeys)
		.where(and(eq(apiKeys.userId, userId), eq(apiKeys.kind, "device")))
		.orderBy(desc(apiKeys.createdAt));
	const push = await db.select({ apiKeyId: pushDevices.apiKeyId }).from(pushDevices).where(eq(pushDevices.userId, userId));
	const withPush = new Set(push.map((row) => row.apiKeyId));
	return keys.map(({ scopes, ...key }) => ({ ...key, scopes: parseScopes(scopes), pushEnabled: withPush.has(key.id) }));
}

/** Returns whether a key was removed. Its push registrations cascade. */
export async function revokeDeviceKey(env: CloudflareEnv, userId: string, keyId: string): Promise<boolean> {
	const db = getDb(env);
	const removed = await db
		.delete(apiKeys)
		.where(and(eq(apiKeys.id, keyId), eq(apiKeys.userId, userId), eq(apiKeys.kind, "device")))
		.returning({ id: apiKeys.id });
	return removed.length > 0;
}

export async function revokeAllDeviceKeys(env: CloudflareEnv, userId: string): Promise<void> {
	await getDb(env).delete(apiKeys).where(and(eq(apiKeys.userId, userId), eq(apiKeys.kind, "device")));
}
