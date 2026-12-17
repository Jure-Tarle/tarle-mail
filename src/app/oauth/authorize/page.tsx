import { cookies, headers } from "next/headers";
import { getDb } from "@/db";
import { getUserFromSession, SESSION_COOKIE } from "@/lib/auth/session";
import { getEnv } from "@/lib/cloudflare";
import { listAccessibleMailboxes } from "@/lib/mailboxes/access";
import { OAuthError, publicOrigin, validateAuthorizeRequest } from "@/lib/mcp/oauth";
import { ConsentClient } from "./consent-client";

export const dynamic = "force-dynamic";

/**
 * The page an MCP client (Claude) opens in the browser to connect. It stays behind Cloudflare Access and
 * needs the Tarle Mail session; the user picks mailboxes and permissions, and the choice becomes an MCP key.
 */
export default async function AuthorizePage({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
	const raw = await searchParams;
	const params: Record<string, string> = {};
	for (const [name, value] of Object.entries(raw)) if (typeof value === "string") params[name] = value;
	const env = getEnv();
	const db = getDb(env);
	const headerList = await headers();
	const host = headerList.get("x-forwarded-host") ?? headerList.get("host") ?? "localhost";
	const proto = headerList.get("x-forwarded-proto") ?? (host.startsWith("localhost") || host.startsWith("127.0.0.1") ? "http" : "https");
	const origin = publicOrigin(env, new Request(`${proto}://${host}/oauth/authorize`, { headers: headerList }));

	let clientName = "";
	let redirectHost = "";
	let requestedScopes: string[] = [];
	let problem: string | null = null;
	try {
		const request = await validateAuthorizeRequest(db, params, origin);
		clientName = request.client.name;
		redirectHost = new URL(request.redirectUri).host;
		requestedScopes = request.requestedScopes;
	} catch (error) {
		if (!(error instanceof OAuthError)) throw error;
		// Shown here, never sent back to the client's address: anyone may register a client, so a redirect on a
		// malformed request would turn this trusted page into an open redirect (RFC 9700 §4.11.2).
		problem = error.description;
	}

	const user = problem ? null : await getUserFromSession(env, (await cookies()).get(SESSION_COOKIE)?.value);
	const signedIn = Boolean(user && !user.disabled && !user.deletedAt);
	const mailboxes = user && signedIn
		? (await listAccessibleMailboxes(db, user)).map((mailbox) => ({ id: mailbox.id, address: `${mailbox.localPart}@${mailbox.hostname}`, name: mailbox.displayName ?? "" }))
		: [];

	return (
		<ConsentClient
			params={params}
			problem={problem}
			signedIn={signedIn}
			clientName={clientName}
			redirectHost={redirectHost}
			requestedScopes={requestedScopes}
			mailboxes={mailboxes}
		/>
	);
}
