import { NextResponse } from "next/server";
import { getEnv } from "@/lib/cloudflare";
import { getDb } from "@/db";
import { requireUser } from "@/lib/auth/cookies";
import { getLicenseEntitlements } from "@/lib/licenses/service";
import { tracksAccountIdentity } from "@/lib/profile/identity-utils";
import { createMailbox } from "@/lib/admin/mailboxes";
import { getMailboxDomainAddresses } from "@/lib/mailboxes/domain-addresses";
import { readMailboxPreferences } from "@/lib/mailboxes/order";
import { sortByMailboxOrder } from "@/lib/mailboxes/order-utils";
import { ensurePersonalMailbox } from "./utils";

export async function GET(request: Request) {
	const env = getEnv();
	const user = await requireUser(env, request);
	const db = getDb(env);
	const preferences = await readMailboxPreferences(db, user.id);
	const rows = sortByMailboxOrder(await ensurePersonalMailbox(env, db, user), preferences.order);
	const entitlements = await getLicenseEntitlements(env);
	return NextResponse.json({
		mailboxes: await Promise.all(rows.map(async (mailbox) => ({
			...mailbox,
			...(mailbox.userId === user.id && tracksAccountIdentity(mailbox, user.email)
				? { displayName: user.name, hasAvatar: !!user.avatarKey }
				: {}),
			senderAddresses: await getMailboxDomainAddresses(db, mailbox),
			color: preferences.colors[mailbox.id] ?? null,
		}))),
		canCreateShared: user.role === "admin" && entitlements.canShareMailboxes,
	});
}

export async function POST(request: Request) {
	const env = getEnv();
	const user = await requireUser(env, request);
	return createMailbox(env, user, request);
}
