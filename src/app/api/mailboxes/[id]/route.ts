import { eq } from "drizzle-orm";
import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { mailboxes, users } from "@/db/schema";
import { requireUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { removeMailboxDomainRouting } from "@/lib/mailboxes/domain-addresses";
import { getMailboxSettings, updateMailboxSettings } from "@/lib/settings/mailbox-settings";
import type { MailboxRouteParams } from "./types";

export async function GET(request: Request, { params }: MailboxRouteParams) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return getMailboxSettings(env, user, id);
}

export async function PATCH(request: Request, { params }: MailboxRouteParams) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return updateMailboxSettings(env, user, id, request);
}

export async function DELETE(request: Request, { params }: MailboxRouteParams) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	const db = getDb(env);
	const [mailbox] = await db.select().from(mailboxes).where(eq(mailboxes.id, id)).limit(1);
	if (!mailbox) return NextResponse.json({ error: "Mailbox not found" }, { status: 404 });

	let allowed = mailbox.userId === user.id && user.canManageMailboxes;
	if (!allowed && user.role === "admin") {
		const [owner] = await db.select({ createdByUserId: users.createdByUserId }).from(users).where(eq(users.id, mailbox.userId)).limit(1);
		allowed = mailbox.userId === user.id || owner?.createdByUserId === user.id;
	}
	if (!allowed) return NextResponse.json({ error: "Forbidden" }, { status: 403 });

	try {
		await removeMailboxDomainRouting(env, db, {
			id: mailbox.id,
			domainId: mailbox.domainId,
			localPart: mailbox.localPart,
			useAllDomains: mailbox.useAllDomains,
		});
	} catch (err) {
		const message = err instanceof Error ? err.message : "Failed to remove Cloudflare routing rule";
		return NextResponse.json({ error: message }, { status: 502 });
	}

	await db.delete(mailboxes).where(eq(mailboxes.id, id));
	return NextResponse.json({ ok: true });
}
