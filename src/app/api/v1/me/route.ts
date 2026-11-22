import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { canManageDomains, canManageUsers, isPrimaryAdmin } from "@/lib/auth/admin";
import { CLOUD_ATTACHMENT_THRESHOLD_BYTES, getOutboundAttachmentMaxMb } from "@/lib/email/attachment-policy";
import { listAccessibleMailboxes } from "@/lib/mailboxes/access";

/**
 * The signed-in account as the native apps see it: role and capabilities as they are now (a role
 * change shows on the next call), the scopes and kind of the calling key, the attachment policy, and
 * the mailboxes the key may use (all the account's, or the subset the key is restricted to).
 */
export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "jmap");
	if (auth instanceof Response) return auth;
	const { user, key, mailboxIds } = auth;

	const [maxMb, accessible] = await Promise.all([getOutboundAttachmentMaxMb(env), listAccessibleMailboxes(getDb(env), user)]);
	const allowed = mailboxIds ? new Set(mailboxIds) : null;
	return NextResponse.json(
		{
			id: user.id,
			email: user.email,
			name: user.name,
			role: user.role,
			isPrimaryAdmin: isPrimaryAdmin(user),
			canManageUsers: canManageUsers(user),
			canManageDomains: canManageDomains(user),
			driveEnabled: user.driveEnabled,
			requireSecondFactor: user.requireSecondFactor,
			totpEnabled: user.totpEnabled,
			timeZone: user.timeZone,
			scopes: key.scopes,
			keyKind: key.keyKind,
			attachmentPolicy: { maxMb, cloudThresholdBytes: CLOUD_ATTACHMENT_THRESHOLD_BYTES },
			mailboxes: accessible
				.filter((mailbox) => !allowed || allowed.has(mailbox.id))
				.map((mailbox) => ({
					id: mailbox.id,
					address: `${mailbox.localPart}@${mailbox.hostname}`,
					displayName: mailbox.displayName,
					type: mailbox.type,
					permission: mailbox.permission,
					isPrimary: mailbox.isPrimary,
				})),
		},
		{ headers: { "Cache-Control": "no-store" } },
	);
}
