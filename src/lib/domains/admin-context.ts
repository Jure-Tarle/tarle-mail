import { NextResponse } from "next/server";
import { canManageDomains } from "@/lib/auth/admin";
import { hasValidSessionMutationOrigin } from "@/lib/auth/origin";
import type { SessionUser } from "@/lib/auth/types";

export type DomainAdminUser = Pick<SessionUser, "id" | "role" | "isPrimaryAdmin" | "canManageDomains" | "canManageMailboxes" | "createdByUserId">;

/**
 * What a domain administration handler needs. The web session routes and `/api/v1/admin/*` call the
 * same handlers; `native` is set by the latter, where the session `Origin` check does not apply and
 * provider credentials are refused.
 */
export type DomainAdminContext = {
	env: CloudflareEnv;
	user: DomainAdminUser;
	request: Request;
	native?: boolean;
};

export const forbidden = () => NextResponse.json({ error: "Forbidden" }, { status: 403 });
export const notFound = () => NextResponse.json({ error: "Not found" }, { status: 404 });
export const noStore = { "Cache-Control": "no-store" };
export const readJson = (request: Request) => request.json().catch(() => null);

/** The caller must manage domains, and a session mutation must come from the app's own origin. */
export function denyUnlessManager(ctx: DomainAdminContext, mutation: boolean): NextResponse | null {
	if (!canManageDomains(ctx.user)) return forbidden();
	if (mutation && !ctx.native && !hasValidSessionMutationOrigin(ctx.request)) return NextResponse.json({ error: "Invalid origin" }, { status: 403 });
	return null;
}

/** Routing rules have no canManageDomains gate of their own (the domain lookup carries it), only the session origin check. */
export function denyUnlessSession(ctx: DomainAdminContext): NextResponse | null {
	if (!ctx.native && !hasValidSessionMutationOrigin(ctx.request)) return NextResponse.json({ error: "Invalid origin" }, { status: 403 });
	return null;
}

const CREDENTIAL_FIELD = /key|secret|password|passwd|token|credential|smtp|username|passphrase|authorization|auth/i;

function hasCredentialField(value: unknown, depth = 0): boolean {
	if (!value || typeof value !== "object" || depth > 3) return false;
	return Object.entries(value).some(([name, child]) => CREDENTIAL_FIELD.test(name) || hasCredentialField(child, depth + 1));
}

/**
 * Provider credentials (Resend key, AWS keys, SMTP login) are entered in the web administration only.
 * A native request that carries any is refused before anything is read or stored.
 */
export function rejectCredentials(ctx: DomainAdminContext, body: unknown): NextResponse | null {
	if (!ctx.native || !hasCredentialField(body)) return null;
	return NextResponse.json(
		{ error: "Provider credentials cannot be sent from the app. Enter them in the web administration.", code: "credentials_web_only" },
		{ status: 400 },
	);
}
