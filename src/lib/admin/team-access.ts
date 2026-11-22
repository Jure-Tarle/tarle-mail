import { NextResponse } from "next/server";
import { isAdmin } from "@/lib/auth/admin";
import type { SessionUser } from "@/lib/auth/types";
import { getLicenseEntitlements } from "@/lib/licenses/service";

/**
 * The checks the web routes and the native `/api/v1/admin/**` routes share once the caller is
 * authenticated: an admin on an installation licensed to manage accounts. Returns the error response, or null.
 */
export async function teamAdminError(env: CloudflareEnv, user: Pick<SessionUser, "role">): Promise<NextResponse | null> {
	if (!isAdmin(user)) return NextResponse.json({ error: "Forbidden" }, { status: 403 });
	if (!(await getLicenseEntitlements(env)).canManageAccounts) {
		return NextResponse.json({ error: "A Pro or Team license is required to manage accounts" }, { status: 403 });
	}
	return null;
}

/** Installation licensed for Team-only mailbox sharing. */
export async function sharingLicenseError(env: CloudflareEnv): Promise<NextResponse | null> {
	if ((await getLicenseEntitlements(env)).canShareMailboxes) return null;
	return NextResponse.json({ error: "A Team license is required to share inboxes" }, { status: 403 });
}

/** `teamAdminError` plus the sharing licence. */
export async function teamSharingAdminError(env: CloudflareEnv, user: Pick<SessionUser, "role">): Promise<NextResponse | null> {
	return (await teamAdminError(env, user)) ?? (await sharingLicenseError(env));
}
