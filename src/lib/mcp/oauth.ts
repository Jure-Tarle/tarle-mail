import { and, eq, gt, lt, notExists, sql } from "drizzle-orm";
import { type AppDatabase, getDb } from "@/db";
import { apiKeys, mcpKeyMailboxes, oauthClients, oauthCodes, oauthTokens } from "@/db/schema";
import { generateApiKey, hashApiKey, scopesToJson, timingSafeEqualText } from "@/lib/api-keys";
import type { SessionUser } from "@/lib/auth/types";
import { newId } from "@/lib/ids";
import { getMailboxAccessLevel } from "@/lib/mailboxes/access";

/**
 * OAuth 2.1 for the MCP endpoint, so MCP clients (Claude connectors, Claude Code) connect by signing in
 * instead of pasting a key. Public clients only: dynamic registration (RFC 7591), authorization code with
 * PKCE S256, rotating refresh tokens. A completed grant becomes an ordinary MCP key of the user, with the
 * scopes and mailboxes chosen on the consent screen; it is listed and revoked under Settings → API keys,
 * and revoking it deletes its tokens. Codes and tokens are stored as SHA-256 only.
 */

export const OAUTH_MCP_SCOPES = ["mcp:read", "mcp:draft", "mcp:organize", "mcp:request-send", "mcp:calendar-read", "mcp:calendar-write"] as const;
export type OAuthMcpScope = (typeof OAUTH_MCP_SCOPES)[number];

export const ACCESS_TOKEN_PREFIX = "tma_";
const REFRESH_TOKEN_PREFIX = "tmr_";
const CODE_PREFIX = "tmc_";
export const ACCESS_TOKEN_TTL_SECONDS = 60 * 60;
export const REFRESH_TOKEN_TTL_SECONDS = 30 * 24 * 60 * 60;
const CODE_TTL_SECONDS = 120;
const MAX_REDIRECT_URIS = 5;
const MAX_URI_LENGTH = 512;
const MAX_MAILBOXES = 30;

export class OAuthError extends Error {
	constructor(readonly code: string, readonly description: string, readonly status = 400) {
		super(description);
	}
}

export type OAuthClient = { id: string; name: string; redirectUris: string[] };

/** The public origin of this server, the same way `/mcp` determines it. */
export function publicOrigin(env: Pick<CloudflareEnv, "APP_URL">, request: Request): string {
	const url = new URL(request.url);
	if (!env.APP_URL) return url.origin;
	const appUrl = new URL(env.APP_URL);
	const forwardedHost = (request.headers.get("x-forwarded-host")?.split(",")[0] ?? request.headers.get("Host") ?? "").trim();
	return forwardedHost === appUrl.host || url.host === appUrl.host ? appUrl.origin : url.origin;
}

export function protectedResourceMetadata(origin: string) {
	return {
		resource: `${origin}/mcp`,
		authorization_servers: [origin],
		scopes_supported: [...OAUTH_MCP_SCOPES],
		bearer_methods_supported: ["header"],
		resource_name: "Tarle Mail",
	};
}

export function authorizationServerMetadata(origin: string) {
	return {
		issuer: origin,
		authorization_endpoint: `${origin}/oauth/authorize`,
		token_endpoint: `${origin}/oauth/token`,
		registration_endpoint: `${origin}/oauth/register`,
		response_types_supported: ["code"],
		grant_types_supported: ["authorization_code", "refresh_token"],
		code_challenge_methods_supported: ["S256"],
		token_endpoint_auth_methods_supported: ["none"],
		scopes_supported: [...OAUTH_MCP_SCOPES],
	};
}

const LOOPBACK_HOSTS = new Set(["localhost", "127.0.0.1", "[::1]"]);

/** https, or http to a loopback address (native clients such as Claude Code); never a fragment or user info. */
export function isAllowedRedirectUri(value: unknown): value is string {
	if (typeof value !== "string" || !value || value.length > MAX_URI_LENGTH) return false;
	let url: URL;
	try { url = new URL(value); } catch { return false; }
	if (url.hash || url.username || url.password) return false;
	if (url.protocol === "https:") return true;
	return url.protocol === "http:" && LOOPBACK_HOSTS.has(url.hostname);
}

function cleanName(value: unknown): string {
	const name = typeof value === "string" ? value.replace(/[\u0000-\u001f\u007f]/g, "").trim() : "";
	return (name || "MCP client").slice(0, 80);
}

export async function registerClient(db: AppDatabase, body: unknown): Promise<OAuthClient & { createdAt: number }> {
	if (!body || typeof body !== "object") throw new OAuthError("invalid_client_metadata", "Expected a JSON object.");
	const metadata = body as Record<string, unknown>;
	const redirectUris = metadata.redirect_uris;
	if (!Array.isArray(redirectUris) || !redirectUris.length || redirectUris.length > MAX_REDIRECT_URIS) throw new OAuthError("invalid_redirect_uri", "Register one to five redirect URIs.");
	if (!redirectUris.every(isAllowedRedirectUri)) throw new OAuthError("invalid_redirect_uri", "Redirect URIs must use https, or http to localhost.");
	const method = metadata.token_endpoint_auth_method;
	if (method !== undefined && method !== "none") throw new OAuthError("invalid_client_metadata", "Only public clients (token_endpoint_auth_method none) are supported.");
	const grantTypes = metadata.grant_types;
	if (grantTypes !== undefined && (!Array.isArray(grantTypes) || grantTypes.some((type) => type !== "authorization_code" && type !== "refresh_token"))) throw new OAuthError("invalid_client_metadata", "Only authorization_code and refresh_token are supported.");
	const responseTypes = metadata.response_types;
	if (responseTypes !== undefined && (!Array.isArray(responseTypes) || responseTypes.some((type) => type !== "code"))) throw new OAuthError("invalid_client_metadata", "Only the code response type is supported.");
	const client = { id: newId("mcpc"), name: cleanName(metadata.client_name), redirectUris: [...new Set(redirectUris as string[])] };
	const createdAt = new Date();
	await db.insert(oauthClients).values({ id: client.id, name: client.name, redirectUris: JSON.stringify(client.redirectUris), createdAt });
	return { ...client, createdAt: Math.floor(createdAt.getTime() / 1000) };
}

export async function findClient(db: AppDatabase, clientId: string | null | undefined): Promise<OAuthClient | null> {
	if (!clientId || clientId.length > 64) return null;
	const [row] = await db.select().from(oauthClients).where(eq(oauthClients.id, clientId)).limit(1);
	if (!row) return null;
	let redirectUris: string[] = [];
	try { redirectUris = JSON.parse(row.redirectUris); } catch { /* an unreadable row has no valid redirect */ }
	return { id: row.id, name: row.name, redirectUris: Array.isArray(redirectUris) ? redirectUris : [] };
}

export type AuthorizeRequest = { client: OAuthClient; redirectUri: string; codeChallenge: string; state: string | null; requestedScopes: OAuthMcpScope[] };

const CHALLENGE_PATTERN = /^[A-Za-z0-9_-]{43}$/;

/**
 * Checks an authorization request. Errors about the client or the redirect URI must not redirect
 * (`redirectable: false`); the others go back to the client as `error=` on its redirect URI.
 */
export async function validateAuthorizeRequest(db: AppDatabase, params: URLSearchParams | Record<string, string | undefined>, origin: string): Promise<AuthorizeRequest> {
	const get = (name: string) => (params instanceof URLSearchParams ? params.get(name) : params[name]) ?? null;
	const client = await findClient(db, get("client_id"));
	if (!client) throw new OAuthError("invalid_client", "Unknown client.");
	const redirectUri = get("redirect_uri");
	if (!redirectUri || !client.redirectUris.includes(redirectUri)) throw new OAuthError("invalid_request", "The redirect URI is not registered for this client.");
	const redirectable = (code: string, description: string) => Object.assign(new OAuthError(code, description), { redirectUri, state: get("state") });
	if (get("response_type") !== "code") throw redirectable("unsupported_response_type", "Only the code response type is supported.");
	const codeChallenge = get("code_challenge") ?? "";
	if (get("code_challenge_method") !== "S256" || !CHALLENGE_PATTERN.test(codeChallenge)) throw redirectable("invalid_request", "PKCE with S256 is required.");
	const resource = get("resource");
	if (resource && resource.replace(/\/$/, "") !== `${origin}/mcp`) throw redirectable("invalid_target", "Unknown resource.");
	const requested = (get("scope") ?? "").split(" ").filter(Boolean);
	const requestedScopes = requested.filter((scope): scope is OAuthMcpScope => (OAUTH_MCP_SCOPES as readonly string[]).includes(scope));
	return { client, redirectUri, codeChallenge, state: get("state"), requestedScopes };
}

/** The error redirect for a request that passed the client and redirect checks. */
export function errorRedirect(error: OAuthError & { redirectUri?: string; state?: string | null }): string | null {
	if (!error.redirectUri) return null;
	const url = new URL(error.redirectUri);
	url.searchParams.set("error", error.code);
	url.searchParams.set("error_description", error.description);
	if (error.state) url.searchParams.set("state", error.state);
	return url.toString();
}

function randomSecret(prefix: string): string {
	const bytes = crypto.getRandomValues(new Uint8Array(32));
	let binary = "";
	for (const byte of bytes) binary += String.fromCharCode(byte);
	return prefix + btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function s256(verifier: string): Promise<string> {
	const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier)));
	let binary = "";
	for (const byte of digest) binary += String.fromCharCode(byte);
	return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

async function readableMailboxes(db: AppDatabase, user: SessionUser, mailboxIds: string[]): Promise<string[]> {
	const readable: string[] = [];
	for (const mailboxId of mailboxIds) if ((await getMailboxAccessLevel(db, user, mailboxId))?.canRead) readable.push(mailboxId);
	return readable;
}

/** Records the user's consent and returns the client redirect with a one-time code. */
export async function approveAuthorization(db: AppDatabase, user: SessionUser, request: AuthorizeRequest, grant: { scopes: string[]; mailboxIds: string[] }): Promise<string> {
	const scopes = [...new Set(grant.scopes)].filter((scope): scope is OAuthMcpScope => (OAUTH_MCP_SCOPES as readonly string[]).includes(scope));
	if (!scopes.length || scopes.length !== new Set(grant.scopes).size) throw new OAuthError("invalid_scope", "Choose at least one permission.");
	const mailboxIds = [...new Set(grant.mailboxIds)];
	if (mailboxIds.length > MAX_MAILBOXES) throw new OAuthError("invalid_request", "Too many mailboxes.");
	if (!mailboxIds.length && scopes.some((scope) => !scope.startsWith("mcp:calendar-"))) throw new OAuthError("invalid_request", "Choose a mailbox for mail permissions.");
	if ((await readableMailboxes(db, user, mailboxIds)).length !== mailboxIds.length) throw new OAuthError("access_denied", "Mailbox not found.", 403);
	const code = randomSecret(CODE_PREFIX);
	await db.delete(oauthCodes).where(lt(oauthCodes.expiresAt, new Date()));
	await db.insert(oauthCodes).values({
		codeHash: await hashApiKey(code),
		clientId: request.client.id,
		userId: user.id,
		redirectUri: request.redirectUri,
		codeChallenge: request.codeChallenge,
		scopes: JSON.stringify(scopes),
		mailboxIds: JSON.stringify(mailboxIds),
		expiresAt: new Date(Date.now() + CODE_TTL_SECONDS * 1000),
	});
	const url = new URL(request.redirectUri);
	url.searchParams.set("code", code);
	if (request.state) url.searchParams.set("state", request.state);
	return url.toString();
}

export function denialRedirect(request: AuthorizeRequest): string {
	return errorRedirect(Object.assign(new OAuthError("access_denied", "The user denied access."), { redirectUri: request.redirectUri, state: request.state }))!;
}

export type TokenResponse = { access_token: string; token_type: "Bearer"; expires_in: number; refresh_token: string; scope: string };

async function issueTokens(db: AppDatabase, apiKeyId: string, clientId: string, scopes: string[]): Promise<TokenResponse> {
	const access = randomSecret(ACCESS_TOKEN_PREFIX);
	const refresh = randomSecret(REFRESH_TOKEN_PREFIX);
	const now = Date.now();
	await db.insert(oauthTokens).values([
		{ tokenHash: await hashApiKey(access), kind: "access", apiKeyId, clientId, expiresAt: new Date(now + ACCESS_TOKEN_TTL_SECONDS * 1000) },
		{ tokenHash: await hashApiKey(refresh), kind: "refresh", apiKeyId, clientId, expiresAt: new Date(now + REFRESH_TOKEN_TTL_SECONDS * 1000) },
	]);
	return { access_token: access, token_type: "Bearer", expires_in: ACCESS_TOKEN_TTL_SECONDS, refresh_token: refresh, scope: scopes.join(" ") };
}

function parseList(value: string): string[] {
	try {
		const parsed: unknown = JSON.parse(value);
		return Array.isArray(parsed) ? parsed.filter((item): item is string => typeof item === "string") : [];
	} catch {
		return [];
	}
}

export async function exchangeCode(db: AppDatabase, input: { code?: string | null; clientId?: string | null; redirectUri?: string | null; codeVerifier?: string | null }): Promise<TokenResponse> {
	if (!input.code || !input.code.startsWith(CODE_PREFIX) || input.code.length > 128) throw new OAuthError("invalid_grant", "Unknown or expired code.");
	const codeHash = await hashApiKey(input.code);
	const [row] = await db.select().from(oauthCodes).where(eq(oauthCodes.codeHash, codeHash)).limit(1);
	if (!row) throw new OAuthError("invalid_grant", "Unknown or expired code.");
	// Single use: whoever deletes the row owns the exchange; a replay finds nothing.
	const deleted = await db.delete(oauthCodes).where(eq(oauthCodes.codeHash, codeHash)).returning({ codeHash: oauthCodes.codeHash });
	if (!deleted.length || row.expiresAt.getTime() <= Date.now()) throw new OAuthError("invalid_grant", "Unknown or expired code.");
	if (input.clientId !== row.clientId || input.redirectUri !== row.redirectUri) throw new OAuthError("invalid_grant", "The code was issued to another client or redirect URI.");
	const verifier = input.codeVerifier ?? "";
	if (!/^[A-Za-z0-9._~-]{43,128}$/.test(verifier) || !timingSafeEqualText(await s256(verifier), row.codeChallenge)) throw new OAuthError("invalid_grant", "PKCE verification failed.");
	const client = await findClient(db, row.clientId);
	if (!client) throw new OAuthError("invalid_client", "Unknown client.", 401);
	const scopes = parseList(row.scopes);
	const mailboxIds = parseList(row.mailboxIds);
	// The key is an ordinary MCP key whose secret nobody receives: the client only ever holds OAuth tokens.
	const { prefix, hash, sha256 } = await generateApiKey();
	const apiKeyId = newId("key");
	await db.insert(apiKeys).values({ id: apiKeyId, kind: "mcp", userId: row.userId, name: client.name, prefix, keyHash: hash, keySha256: sha256, scopes: scopesToJson(scopes) });
	if (mailboxIds.length) await db.insert(mcpKeyMailboxes).values(mailboxIds.map((mailboxId) => ({ keyId: apiKeyId, mailboxId })));
	return issueTokens(db, apiKeyId, client.id, scopes);
}

export async function refreshTokens(db: AppDatabase, input: { refreshToken?: string | null; clientId?: string | null }): Promise<TokenResponse> {
	if (!input.refreshToken || !input.refreshToken.startsWith(REFRESH_TOKEN_PREFIX) || input.refreshToken.length > 128) throw new OAuthError("invalid_grant", "Unknown or expired refresh token.");
	const tokenHash = await hashApiKey(input.refreshToken);
	const [row] = await db.select().from(oauthTokens).where(eq(oauthTokens.tokenHash, tokenHash)).limit(1);
	if (!row || row.kind === "access") throw new OAuthError("invalid_grant", "Unknown or expired refresh token.");
	// Rotation: the presented refresh token is spent whether or not the rest succeeds. A spent one stays on
	// record until it would have expired, so presenting it again shows that it was copied: then every token
	// of this grant is revoked (OAuth 2.1 §4.3.1). The key stays listed, and the user can connect again.
	const spent = row.kind === "refresh"
		? await db.update(oauthTokens).set({ kind: "spent" }).where(and(eq(oauthTokens.tokenHash, tokenHash), eq(oauthTokens.kind, "refresh"))).returning({ tokenHash: oauthTokens.tokenHash })
		: [];
	if (!spent.length) {
		if (row.expiresAt.getTime() > Date.now()) await db.delete(oauthTokens).where(eq(oauthTokens.apiKeyId, row.apiKeyId));
		throw new OAuthError("invalid_grant", "Unknown or expired refresh token.");
	}
	if (row.clientId !== input.clientId || row.expiresAt.getTime() <= Date.now()) throw new OAuthError("invalid_grant", "Unknown or expired refresh token.");
	const [key] = await db.select({ id: apiKeys.id, scopes: apiKeys.scopes }).from(apiKeys).where(eq(apiKeys.id, row.apiKeyId)).limit(1);
	if (!key) throw new OAuthError("invalid_grant", "The access was revoked.");
	await db.delete(oauthTokens).where(and(eq(oauthTokens.apiKeyId, key.id), lt(oauthTokens.expiresAt, new Date())));
	return issueTokens(db, key.id, row.clientId, parseList(key.scopes));
}

/** The MCP key behind a live access token, or null. */
export async function findAccessTokenKeyId(db: AppDatabase, token: string): Promise<string | null> {
	if (!token.startsWith(ACCESS_TOKEN_PREFIX) || token.length > 128) return null;
	const tokenHash = await hashApiKey(token);
	const [row] = await db
		.select({ apiKeyId: oauthTokens.apiKeyId })
		.from(oauthTokens)
		.where(and(eq(oauthTokens.tokenHash, tokenHash), eq(oauthTokens.kind, "access"), gt(oauthTokens.expiresAt, new Date())))
		.limit(1);
	return row?.apiKeyId ?? null;
}

const UNUSED_CLIENT_TTL_MS = 24 * 60 * 60 * 1000;

/**
 * Daily cleanup: drops expired codes and tokens (spent refresh tokens included) and every client registration
 * older than a day that holds no token, so open registration cannot grow the database without bound.
 */
export async function pruneOAuthState(bindings: Pick<CloudflareEnv, "DB">, now: Date): Promise<void> {
	const db = getDb(bindings);
	await db.delete(oauthCodes).where(lt(oauthCodes.expiresAt, now));
	await db.delete(oauthTokens).where(lt(oauthTokens.expiresAt, now));
	await db.delete(oauthClients).where(and(
		lt(oauthClients.createdAt, new Date(now.getTime() - UNUSED_CLIENT_TTL_MS)),
		notExists(db.select({ one: sql`1` }).from(oauthTokens).where(eq(oauthTokens.clientId, oauthClients.id))),
	));
}
