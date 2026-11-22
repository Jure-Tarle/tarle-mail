import { getMailboxStorage } from "@/lib/admin/mailboxes";
import { requireUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import type { MailboxRouteParams } from "../types";

export async function GET(request: Request, { params }: MailboxRouteParams) {
	const { id } = await params;
	const env = getEnv();
	const user = await requireUser(env, request);
	return getMailboxStorage(env, user, id, new URL(request.url).searchParams.get("detail") === "1");
}
