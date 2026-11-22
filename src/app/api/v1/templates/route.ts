import { NextResponse } from "next/server";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { getEnv } from "@/lib/cloudflare";
import { createTemplate, listTemplates, type TemplateInput } from "@/lib/templates/service";

/** Same as `GET /api/templates`, limited to the key's mailboxes. */
export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	return NextResponse.json({ templates: await listTemplates(env, auth.user.id, auth.mailboxIds) });
}

/** Same as `POST /api/templates`; the sender mailbox must also be one the key may use. */
export async function POST(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	const input = (await request.json().catch(() => null)) as TemplateInput | null;
	return createTemplate(env, auth.user.id, input, auth.mailboxIds);
}
