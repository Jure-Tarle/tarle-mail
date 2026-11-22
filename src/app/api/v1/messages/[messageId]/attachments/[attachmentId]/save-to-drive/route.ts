import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { messageOutsideKeyScope } from "@/lib/api/native-mailbox-scope";
import { hasScope } from "@/lib/api/key-auth";
import { getEnv } from "@/lib/cloudflare";
import { driveAccessError } from "@/lib/drive/auth";
import { saveAttachmentToDrive } from "@/lib/drive/save-attachment";

/** Same as `POST /api/messages/[messageId]/attachments/[attachmentId]/save-to-drive`. Needs the `drive` scope as well as `mail:extras`. */
export async function POST(request: Request, { params }: { params: Promise<{ messageId: string; attachmentId: string }> }) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	if (!hasScope(auth.key.scopes, "drive")) return NextResponse.json({ error: "Forbidden" }, { status: 403 });
	const denied = driveAccessError(auth.user);
	if (denied) return denied;
	const { messageId, attachmentId } = await params;
	const db = getDb(env);
	const outside = await messageOutsideKeyScope(db, auth.mailboxIds, messageId);
	if (outside) return outside;
	return saveAttachmentToDrive({ env, db, user: auth.user }, messageId, attachmentId);
}
