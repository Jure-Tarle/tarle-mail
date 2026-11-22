import { aliasedTable, desc, eq, inArray } from "drizzle-orm";
import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { auditLogs, domains, mailboxes, users } from "@/db/schema";

/** The sign-in log behind `/api/audit-logs`, `/api/activity` and their v1 twins. */
const MAX_LIMIT = 200;
const DEFAULT_LIMIT = 100;
const SIGN_IN_ACTIONS = ["auth.login", "auth.logout"];

/** `limit` (default 100, at most 200) and `offset` (default 0) from the query string. */
function readPaging(request: Request) {
	const params = new URL(request.url).searchParams;
	const limit = Number(params.get("limit") ?? DEFAULT_LIMIT);
	const offset = Number(params.get("offset") ?? 0);
	return {
		limit: Number.isInteger(limit) && limit > 0 ? Math.min(limit, MAX_LIMIT) : DEFAULT_LIMIT,
		offset: Number.isSafeInteger(offset) && offset > 0 ? offset : 0,
	};
}

export async function listAuditLogs(env: CloudflareEnv, request: Request) {
	const { limit, offset } = readPaging(request);
	const targetUsers = aliasedTable(users, "target_users");
	const rows = await getDb(env)
		.select({
			id: auditLogs.id,
			action: auditLogs.action,
			metadata: auditLogs.metadata,
			createdAt: auditLogs.createdAt,
			actorEmail: users.email,
			targetEmail: targetUsers.email,
			mailboxLocalPart: mailboxes.localPart,
			mailboxHostname: domains.hostname,
		})
		.from(auditLogs)
		.leftJoin(users, eq(users.id, auditLogs.actorUserId))
		.leftJoin(targetUsers, eq(targetUsers.id, auditLogs.targetUserId))
		.leftJoin(mailboxes, eq(mailboxes.id, auditLogs.mailboxId))
		.leftJoin(domains, eq(domains.id, mailboxes.domainId))
		.where(inArray(auditLogs.action, SIGN_IN_ACTIONS))
		.orderBy(desc(auditLogs.createdAt), desc(auditLogs.id))
		.limit(limit)
		.offset(offset);
	return NextResponse.json({ auditLogs: rows });
}

export async function listActivity(env: CloudflareEnv, request: Request) {
	const { limit, offset } = readPaging(request);
	const rows = await getDb(env)
		.select({
			id: auditLogs.id,
			action: auditLogs.action,
			metadata: auditLogs.metadata,
			createdAt: auditLogs.createdAt,
			actorEmail: users.email,
		})
		.from(auditLogs)
		.leftJoin(users, eq(users.id, auditLogs.actorUserId))
		.where(inArray(auditLogs.action, SIGN_IN_ACTIONS))
		.orderBy(desc(auditLogs.createdAt), desc(auditLogs.id))
		.limit(limit)
		.offset(offset);
	return NextResponse.json({ activities: rows });
}
