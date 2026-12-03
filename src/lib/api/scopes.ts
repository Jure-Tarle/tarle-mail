/**
 * Scopes an API key can be granted. Kept free of server-only imports so the
 * dashboard's key-creation form can import it without pulling in bcrypt.
 * Administrative scopes are issued separately from personal mail keys.
 */
export const API_KEY_SCOPES = ["send", "read", "jmap", "calendar:read", "calendar:write"] as const;

export type ApiKeyScope = (typeof API_KEY_SCOPES)[number];

export const ADMIN_API_KEY_SCOPES = ["domains", "accounts", "mailboxes", "storage"] as const;

/** Scopes the native apps' `/api/v1` routes check. `admin:*` scopes also need an admin token and the admin role. */
export const NATIVE_SCOPES = ["mail:extras", "settings", "contacts", "drive", "agent", "admin:users", "admin:domains", "admin:system"] as const;

export type NativeScope = (typeof NATIVE_SCOPES)[number];
