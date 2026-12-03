import { z } from "zod";
import { getEnv } from "@/lib/cloudflare";
import { getCurrentUser } from "@/lib/auth/cookies";
import { hasValidSessionMutationOrigin } from "@/lib/auth/origin";
import { allowAgentRequest } from "@/lib/agent/rate-limit";
import { readJsonBody } from "@/lib/http/request";
import { agentProviderErrorMessage } from "@/lib/agent/errors";
import { COMPOSE_WRITE_LIMITS, writeComposeText } from "@/lib/agent/compose-write";

const schema = z.object({
	mailboxId: z.string().min(1).max(100),
	mode: z.enum(["write", "revise"]),
	instruction: z.string().trim().min(1).max(COMPOSE_WRITE_LIMITS.instruction),
	body: z.string().max(COMPOSE_WRITE_LIMITS.body).default(""),
	subject: z.string().max(COMPOSE_WRITE_LIMITS.subject).default(""),
	context: z.string().max(COMPOSE_WRITE_LIMITS.context).default(""),
});

/** Writes or revises the body of the email in the composer from a typed or dictated instruction. */
export async function POST(request: Request) {
	const env = getEnv();
	const user = await getCurrentUser(env, request);
	if (!user) return Response.json({ error: "Unauthorized" }, { status: 401 });
	if (!hasValidSessionMutationOrigin(request)) return Response.json({ error: "Invalid origin" }, { status: 403 });
	if (!await allowAgentRequest(env, `compose:${user.id}`)) return Response.json({ error: "Rate limit exceeded" }, { status: 429 });
	const raw = await readJsonBody(request, 64_000).catch(() => null);
	const parsed = schema.safeParse(raw);
	if (!parsed.success) return Response.json({ error: "Invalid request" }, { status: 400 });
	const { mailboxId, ...input } = parsed.data;
	try {
		const result = await writeComposeText({ env, user, mailboxId, origin: "chat" }, input);
		return Response.json(result, { headers: { "Cache-Control": "no-store" } });
	} catch (error) {
		return Response.json({ error: agentProviderErrorMessage(error) }, { status: 400 });
	}
}
