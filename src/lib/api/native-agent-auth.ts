import { NextResponse } from "next/server";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import type { NativeAuth } from "@/lib/api/native-auth";

/**
 * Authenticates a `/api/v1/agent` request: a key with scope `agent`. The assistant reads, drafts and (after the
 * user's confirmation) moves and sends across a mailbox through ids it finds itself, so a key limited to some
 * mailboxes cannot be enforced tool by tool; such keys are refused. Device keys, the only keys that can hold
 * `agent`, have no mailbox restriction and follow `mailbox_access` live like a web session.
 */
export async function authenticateAgentRequest(env: CloudflareEnv, request: Request): Promise<NativeAuth | NextResponse> {
	const auth = await authenticateNativeRequest(env, request, "agent");
	if (auth instanceof Response) return auth;
	if (auth.mailboxIds !== null) return NextResponse.json({ error: "The assistant needs a key without a mailbox restriction" }, { status: 403 });
	return auth;
}
