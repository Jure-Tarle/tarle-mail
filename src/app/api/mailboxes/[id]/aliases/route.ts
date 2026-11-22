import { addAlias, listAliases, removeAlias } from "@/lib/admin/mailboxes";
import { requireUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import type { MailboxRouteParams } from "../types";

export async function GET(request: Request, { params }: MailboxRouteParams) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return listAliases(env, user, id);
}

export async function POST(request: Request, { params }: MailboxRouteParams) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return addAlias(env, user, id, request);
}

export async function DELETE(request: Request, { params }: MailboxRouteParams) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return removeAlias(env, user, id, new URL(request.url).searchParams.get("aliasId"));
}
