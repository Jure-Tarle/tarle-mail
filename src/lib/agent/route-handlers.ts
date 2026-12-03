import { and, desc, eq } from "drizzle-orm";
import { z } from "zod";
import { getDb } from "@/db";
import { agentConversations, agentJobs, mailboxAccess, mailboxAgentSettings, users } from "@/db/schema";
import { createAgentChatStream, getAgentChatHistory, listAgentConversations } from "@/lib/agent/chat";
import { allowAgentRequest } from "@/lib/agent/rate-limit";
import { agentProviderErrorMessage } from "@/lib/agent/errors";
import { confirmAgentAction } from "@/lib/agent/actions";
import { confirmAgentSend, getAgentSendRequest, requestAgentSend } from "@/lib/agent/approvals/utils";
import { getAgentEnabled, getAgentProviderPublicConfig } from "@/lib/agent/provider";
import { parseSenderRules } from "@/lib/agent/sender-rules";
import { rewriteText, REWRITE_ACTIONS } from "@/lib/agent/rewrite";
import { COMPOSE_WRITE_LIMITS, writeComposeText } from "@/lib/agent/compose-write";
import { getMailboxAccessLevel } from "@/lib/mailboxes/access";
import { isTeamMailboxSharingEnabled } from "@/lib/mailboxes/access-utils";
import { pickMailboxSenders } from "@/lib/mailboxes/permissions";
import { isPrimaryAdmin } from "@/lib/auth/admin";
import { readJsonBody } from "@/lib/http/request";
import { getRequestTimeZone } from "@/lib/time/utils";
import type { users as usersTable } from "@/db/schema";

/**
 * The assistant's route logic, shared by the web routes under `/api/agent` (session) and the native routes under
 * `/api/v1/agent` (device key, scope `agent`). Callers authenticate and check the session origin; everything after
 * that lives here, so validation, permissions and responses cannot drift between the two.
 */
type User = typeof usersTable.$inferSelect;

export async function agentAvailability(env: CloudflareEnv) {
	return Response.json({ enabled: await getAgentEnabled(env) }, { headers: { "Cache-Control": "no-store" } });
}

const chatSchema = z.object({ mailboxId: z.string().min(1), conversationId: z.string().nullish(), text: z.string().trim().min(1).max(4_000), timeZone: z.string().max(80).optional(), currentMessageId: z.string().max(100).nullish() });

export async function agentChat(env: CloudflareEnv, user: User, request: Request) {
	if (!await allowAgentRequest(env, `chat:${user.id}`)) return Response.json({ error: "Rate limit exceeded" }, { status: 429 });
	const raw = await readJsonBody(request, 8_000).catch(() => null);
	const parsed = chatSchema.safeParse(raw);
	if (!parsed.success) return Response.json({ error: "Invalid request" }, { status: 400 });
	try {
		const { conversationId, stream } = await createAgentChatStream({ env, user, mailboxId: parsed.data.mailboxId, origin: "chat" }, parsed.data.text, parsed.data.conversationId ?? undefined, request.signal, getRequestTimeZone(request, user.timeZone), parsed.data.currentMessageId ?? undefined);
		return new Response(stream, { headers: { "Content-Type": "application/x-ndjson; charset=utf-8", "Cache-Control": "no-store", "X-Conversation-Id": conversationId } });
	} catch (error) {
		return Response.json({ error: agentProviderErrorMessage(error) }, { status: 400 });
	}
}

export async function agentConversationList(env: CloudflareEnv, user: User, mailboxId: string | null) {
	if (!mailboxId) return Response.json({ error: "Mailbox required" }, { status: 400 });
	try {
		return Response.json({ conversations: await listAgentConversations({ env, user, mailboxId, origin: "chat" }) });
	} catch {
		return Response.json({ error: "Mailbox not found" }, { status: 404 });
	}
}

export async function agentConversationHistory(env: CloudflareEnv, user: User, id: string, mailboxId: string | null) {
	if (!mailboxId) return Response.json({ error: "Mailbox required" }, { status: 400 });
	try { return Response.json({ messages: await getAgentChatHistory({ env, user, mailboxId, origin: "chat" }, id) }); }
	catch { return Response.json({ error: "Conversation not found" }, { status: 404 }); }
}

export async function agentConversationDelete(env: CloudflareEnv, user: User, id: string) {
	await getDb(env).delete(agentConversations).where(and(eq(agentConversations.id, id), eq(agentConversations.userId, user.id)));
	return Response.json({ ok: true });
}

const confirmActionSchema = z.object({ toolMessageId: z.string().min(1) });

export async function agentConfirmAction(env: CloudflareEnv, user: User, request: Request) {
	const parsed = confirmActionSchema.safeParse(await request.json().catch(() => null));
	if (!parsed.success) return Response.json({ error: "Invalid request" }, { status: 400 });
	try { return Response.json(await confirmAgentAction(env, user, parsed.data.toolMessageId)); }
	catch (error) { return Response.json({ error: error instanceof Error ? error.message : "Could not approve action" }, { status: 409 }); }
}

const approvalSchema = z.object({ draftId: z.string().min(1), expectedRevision: z.number().int().positive() });

export async function agentCreateApproval(env: CloudflareEnv, user: User, request: Request) {
	const parsed = approvalSchema.safeParse(await request.json().catch(() => null));
	if (!parsed.success) return Response.json({ error: "Invalid request" }, { status: 400 });
	try { return Response.json(await requestAgentSend(env, user, parsed.data.draftId, parsed.data.expectedRevision)); }
	catch (error) { return Response.json({ error: error instanceof Error ? error.message : "Could not create approval" }, { status: 409 }); }
}

export async function agentGetApproval(env: CloudflareEnv, user: User, id: string) {
	try { return Response.json(await getAgentSendRequest(env, user, id)); }
	catch { return Response.json({ error: "Approval not found" }, { status: 404 }); }
}

export async function agentConfirmApproval(env: CloudflareEnv, user: User, id: string, origin: string) {
	try { return Response.json(await confirmAgentSend(env, user, id, origin)); }
	catch (error) { return Response.json({ error: error instanceof Error ? error.message : "Send could not be confirmed" }, { status: 409 }); }
}

/** Speech recognition runs on Cloudflare Workers AI, so dictation needs no extra key and the audio stays in the account. */
const TRANSCRIPTION_MODEL = "@cf/openai/whisper-large-v3-turbo";
/** About five minutes of compressed speech; the clients stop recording well before this. */
const MAX_AUDIO_BYTES = 8 * 1024 * 1024;

function toBase64(bytes: Uint8Array): string {
	let binary = "";
	for (let index = 0; index < bytes.length; index += 0x8000) binary += String.fromCharCode(...bytes.subarray(index, index + 0x8000));
	return btoa(binary);
}

/**
 * Turns a recorded voice note into text. The body is the raw audio (WAV from the browser's re-encoder or the native
 * apps); `?language=` is the interface language, because the model otherwise assumes English.
 */
export async function agentTranscribe(env: CloudflareEnv, user: User, request: Request) {
	if (!env.AI) return Response.json({ error: "Dictation needs Cloudflare Workers AI" }, { status: 503 });
	if (!(await getAgentEnabled(env))) return Response.json({ error: "The assistant is turned off" }, { status: 403 });
	if (!await allowAgentRequest(env, `transcribe:${user.id}`)) return Response.json({ error: "Rate limit exceeded" }, { status: 429 });

	const declared = Number(request.headers.get("content-length") ?? 0);
	if (declared > MAX_AUDIO_BYTES) return Response.json({ error: "The recording is too long" }, { status: 413 });
	const audio = new Uint8Array(await request.arrayBuffer());
	if (audio.byteLength === 0) return Response.json({ error: "No audio received" }, { status: 400 });
	if (audio.byteLength > MAX_AUDIO_BYTES) return Response.json({ error: "The recording is too long" }, { status: 413 });

	const language = new URL(request.url).searchParams.get("language")?.toLowerCase().split("-")[0];
	try {
		const result = await env.AI.run(TRANSCRIPTION_MODEL, {
			audio: toBase64(audio),
			task: "transcribe",
			...(language && /^[a-z]{2}$/.test(language) ? { language } : {}),
			vad_filter: true,
		} as never) as { text?: string };
		return Response.json({ text: (result.text ?? "").trim() }, { headers: { "Cache-Control": "no-store" } });
	} catch (error) {
		console.error("transcribe", error);
		return Response.json({ error: "Speech could not be recognised" }, { status: 502 });
	}
}

export async function agentJobList(env: CloudflareEnv, user: User, mailboxId: string | null) {
	if (!mailboxId || !(await getMailboxAccessLevel(getDb(env), user, mailboxId))?.canRead) return Response.json({ error: "Mailbox not found" }, { status: 404 });
	const rows = await getDb(env).select({ id: agentJobs.id, status: agentJobs.status, reason: agentJobs.reason, draftId: agentJobs.draftId, sourceMessageId: agentJobs.sourceMessageId, createdAt: agentJobs.createdAt }).from(agentJobs).where(and(eq(agentJobs.mailboxId, mailboxId), eq(agentJobs.reviewerUserId, user.id))).orderBy(desc(agentJobs.createdAt)).limit(30);
	return Response.json({ jobs: rows });
}

export async function agentJobRetry(env: CloudflareEnv, user: User, id: string) {
	const db = getDb(env);
	const [job] = await db.select().from(agentJobs).where(eq(agentJobs.id, id)).limit(1);
	if (!job || job.reviewerUserId !== user.id || !(await getMailboxAccessLevel(db, user, job.mailboxId))?.canSendOnBehalf) return Response.json({ error: "Job not found" }, { status: 404 });
	if (job.status !== "failed") return Response.json({ error: "Job cannot be retried" }, { status: 409 });
	await db.update(agentJobs).set({ status: "pending", attempts: 0, nextAttemptAt: new Date(), leaseUntil: null, reason: null }).where(and(eq(agentJobs.id, id), eq(agentJobs.status, "failed")));
	await env.AGENT_QUEUE?.send({ kind: "agent.draft", jobId: id });
	return Response.json({ ok: true });
}

const settingsSchema = z.object({ mailboxId: z.string().min(1), enabled: z.boolean(), modelId: z.string().max(200).nullable().optional(), autoDraftEnabled: z.boolean(), reviewerUserId: z.string().nullable().optional(), instructions: z.string().max(4_000), autoDraftSkipSenders: z.string().max(8_000).optional(), dailyLimit: z.number().int().min(1).max(100) });

export async function agentGetSettings(env: CloudflareEnv, user: User, mailboxId: string | null) {
	if (!mailboxId) return Response.json({ error: "Mailbox required" }, { status: 400 });
	const db = getDb(env);
	const access = await getMailboxAccessLevel(db, user, mailboxId);
	if (!access?.canRead) return Response.json({ error: "Mailbox not found" }, { status: 404 });
	const [settings] = await db.select().from(mailboxAgentSettings).where(eq(mailboxAgentSettings.mailboxId, mailboxId)).limit(1);
	const reviewers: { id: string; name: string; email: string }[] = [];
	if (access.canManage) {
		const [candidates, delegated, sharingEnabled] = await Promise.all([
			db.select({ id: users.id, name: users.name, email: users.email, disabled: users.disabled }).from(users).limit(200),
			db.select({ userId: mailboxAccess.userId, permission: mailboxAccess.permission }).from(mailboxAccess).where(eq(mailboxAccess.mailboxId, mailboxId)),
			isTeamMailboxSharingEnabled(db),
		]);
		reviewers.push(...pickMailboxSenders(candidates, access.mailbox, delegated, sharingEnabled));
	}
	const agentProvider = await getAgentProviderPublicConfig(env);
	const provider = agentProvider.configured ? { kind: agentProvider.provider === "cloudflare" ? "Cloudflare Workers AI" : agentProvider.preset === "custom" ? "OpenAI-compatible API" : agentProvider.preset, model: agentProvider.model } : null;
	const modelId = settings?.modelId && agentProvider.models.includes(settings.modelId) ? settings.modelId : agentProvider.models[0] ?? null;
	return Response.json({ settings: settings ? { ...settings, enabled: true, modelId } : { mailboxId, enabled: true, modelId, autoDraftEnabled: false, reviewerUserId: access.mailbox.userId, instructions: "", autoDraftSkipSenders: "", dailyLimit: 25 }, models: agentProvider.models, canManage: access.canManage, canConfigureProvider: isPrimaryAdmin(user), providerConfigured: agentProvider.configured, provider, autoReplyEnabled: access.mailbox.autoReplyEnabled, reviewers });
}

/** Parses the settings body; the native route needs the mailbox id before it calls `agentPutSettings`. */
export function parseAgentSettings(body: unknown) {
	return settingsSchema.safeParse(body);
}

export async function agentPutSettings(env: CloudflareEnv, user: User, body: unknown) {
	const parsed = parseAgentSettings(body);
	if (!parsed.success) return Response.json({ error: "Invalid settings" }, { status: 400 });
	const db = getDb(env);
	const access = await getMailboxAccessLevel(db, user, parsed.data.mailboxId);
	if (!access?.canManage) return Response.json({ error: "Mailbox not found or permission denied" }, { status: 403 });
	const reviewerId = parsed.data.reviewerUserId || access.mailbox.userId;
	const [reviewer] = await db.select().from(users).where(eq(users.id, reviewerId)).limit(1);
	if (!reviewer || reviewer.disabled || !(await getMailboxAccessLevel(db, reviewer, parsed.data.mailboxId))?.canSendOnBehalf) return Response.json({ error: "Reviewer needs mailbox send permission" }, { status: 400 });
	if (parsed.data.autoDraftEnabled && access.mailbox.autoReplyEnabled) return Response.json({ error: "Disable the out-of-office auto-reply before enabling AI drafts" }, { status: 400 });
	const agentProvider = await getAgentProviderPublicConfig(env);
	if (parsed.data.modelId && !agentProvider.models.includes(parsed.data.modelId)) return Response.json({ error: "Choose a configured model" }, { status: 400 });
	const modelId = parsed.data.modelId || agentProvider.models[0] || null;
	const skipSenders = parsed.data.autoDraftSkipSenders ?? "";
	const ruleErrors = parseSenderRules(skipSenders).errors;
	if (ruleErrors.length) return Response.json({ error: ruleErrors[0] }, { status: 400 });
	await db.insert(mailboxAgentSettings).values({ ...parsed.data, autoDraftSkipSenders: skipSenders, enabled: true, modelId, reviewerUserId: reviewerId }).onConflictDoUpdate({ target: mailboxAgentSettings.mailboxId, set: { enabled: true, modelId, autoDraftEnabled: parsed.data.autoDraftEnabled, reviewerUserId: reviewerId, instructions: parsed.data.instructions, autoDraftSkipSenders: skipSenders, dailyLimit: parsed.data.dailyLimit, updatedAt: new Date() } });
	if (!parsed.data.autoDraftEnabled) await db.update(agentJobs).set({ status: "skipped", reason: "Auto-drafting disabled" }).where(and(eq(agentJobs.mailboxId, parsed.data.mailboxId), eq(agentJobs.status, "pending")));
	return Response.json({ ok: true });
}

const rewriteSchema = z.object({ mailboxId: z.string().min(1), text: z.string().min(1).max(8_000), action: z.enum(REWRITE_ACTIONS), language: z.string().trim().min(2).max(40).optional() })
	.refine((value) => value.action !== "translate" || !!value.language, { message: "language is required for translate" });

/** Parses the rewrite body; the native route needs the mailbox id before it calls `agentRewrite`. */
export function parseAgentRewrite(body: unknown) {
	return rewriteSchema.safeParse(body);
}

export async function agentRewrite(env: CloudflareEnv, user: User, body: unknown) {
	const parsed = parseAgentRewrite(body);
	if (!parsed.success) return Response.json({ error: "Invalid request" }, { status: 400 });
	if (!(await getAgentEnabled(env))) return Response.json({ error: "The assistant is turned off" }, { status: 403 });
	const db = getDb(env);
	const access = await getMailboxAccessLevel(db, user, parsed.data.mailboxId);
	if (!access?.canSendOnBehalf) return Response.json({ error: "Mailbox not found or permission denied" }, { status: 403 });
	if (!await allowAgentRequest(env, `chat:${user.id}`)) return Response.json({ error: "Rate limit exceeded" }, { status: 429 });
	const [settings] = await db.select({ modelId: mailboxAgentSettings.modelId, instructions: mailboxAgentSettings.instructions }).from(mailboxAgentSettings).where(eq(mailboxAgentSettings.mailboxId, parsed.data.mailboxId)).limit(1);
	try {
		const text = await rewriteText(env, { ...parsed.data, modelId: settings?.modelId ?? null, instructions: settings?.instructions ?? "" });
		return Response.json({ text }, { headers: { "Cache-Control": "no-store" } });
	} catch (error) {
		return Response.json({ error: agentProviderErrorMessage(error) }, { status: 502 });
	}
}

const composeSchema = z.object({
	mailboxId: z.string().min(1).max(100),
	mode: z.enum(["write", "revise"]),
	instruction: z.string().trim().min(1).max(COMPOSE_WRITE_LIMITS.instruction),
	body: z.string().max(COMPOSE_WRITE_LIMITS.body).default(""),
	subject: z.string().max(COMPOSE_WRITE_LIMITS.subject).default(""),
	context: z.string().max(COMPOSE_WRITE_LIMITS.context).default(""),
});

/** Writes or revises a mail body from an instruction for the native composer; answers `{ subject, body }`. */
export async function agentCompose(env: CloudflareEnv, user: User, body: unknown) {
	const parsed = composeSchema.safeParse(body);
	if (!parsed.success) return Response.json({ error: "Invalid request" }, { status: 400 });
	const { mailboxId, ...input } = parsed.data;
	if (input.mode === "revise" && !input.body.trim()) return Response.json({ error: "There is no text to revise" }, { status: 400 });
	if (!(await getAgentEnabled(env))) return Response.json({ error: "The assistant is turned off" }, { status: 403 });
	const access = await getMailboxAccessLevel(getDb(env), user, mailboxId);
	if (!access?.canSendOnBehalf) return Response.json({ error: "Mailbox not found or permission denied" }, { status: 403 });
	if (!await allowAgentRequest(env, `compose:${user.id}`)) return Response.json({ error: "Rate limit exceeded" }, { status: 429 });
	try {
		const result = await writeComposeText({ env, user, mailboxId, origin: "chat" }, input);
		return Response.json(result, { headers: { "Cache-Control": "no-store" } });
	} catch (error) {
		return Response.json({ error: agentProviderErrorMessage(error) }, { status: 502 });
	}
}
