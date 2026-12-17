import { and, count, desc, eq, max } from "drizzle-orm";
import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { webhookDeliveries, webhooks } from "@/db/schema";
import { parseWebhookEvents, runDelivery, sendTestDelivery } from "@/lib/email/webhooks";
import { RequestBodyTooLargeError } from "@/lib/http/errors";
import { readJsonBody } from "@/lib/http/request";
import { newId } from "@/lib/ids";
import { webhookSchema, webhookUpdateSchema } from "@/lib/validators";
import { pageLimit } from "@/lib/http/page-limit";

/**
 * Webhook management behind `/api/webhooks/**` and `/api/v1/admin/system/webhooks/**`. The routes
 * authenticate the primary administrator and pass the user id in; every webhook is looked up by that
 * owner, so another account's id is a 404. Signing secrets are only ever returned by create and rotate.
 */
const MAX_PAYLOAD_PREVIEW = 2000;
// The signing secret is shown once and must not be cached.
const secretHeaders = { "Cache-Control": "no-store" };

type DeliveryStatRow = {
	webhookId: string;
	status: string;
	total: number;
	lastAttemptAt: Date | number | null;
};

type WebhookDeliveryStats = {
	total: number;
	delivered: number;
	failing: number;
	pending: number;
	lastAttemptAt: number | null;
};

/**
 * Aggregate columns bypass Drizzle's timestamp mapper, so `max()` comes back as the raw
 * SQLite value — seconds, since the column uses `mode: "timestamp"`. Normalise to epoch ms.
 */
function toEpochMs(value: Date | number | null | undefined): number | null {
	if (value === null || value === undefined) return null;
	if (value instanceof Date) return value.getTime();
	const numeric = Number(value);
	if (!Number.isFinite(numeric) || numeric <= 0) return null;
	return numeric < 1e12 ? numeric * 1000 : numeric;
}

/** Folds the grouped delivery counts into per-endpoint health for the webhooks list. */
export function summariseDeliveryStats(rows: DeliveryStatRow[], webhookId: string): WebhookDeliveryStats {
	const own = rows.filter((row) => row.webhookId === webhookId);
	const byStatus = (status: string) =>
		own.filter((row) => row.status === status).reduce((sum, row) => sum + row.total, 0);

	const lastAttemptAt = own.reduce<number | null>((latest, row) => {
		const value = toEpochMs(row.lastAttemptAt);
		if (value === null) return latest;
		return latest === null || value > latest ? value : latest;
	}, null);

	return {
		total: own.reduce((sum, row) => sum + row.total, 0),
		delivered: byStatus("delivered"),
		failing: byStatus("failed") + byStatus("exhausted"),
		pending: byStatus("pending") + byStatus("retrying"),
		lastAttemptAt,
	};
}

const notFound = () => NextResponse.json({ error: "Webhook not found" }, { status: 404 });

async function findOwnedWebhook(env: CloudflareEnv, userId: string, id: string) {
	const [hook] = await getDb(env)
		.select()
		.from(webhooks)
		.where(and(eq(webhooks.id, id), eq(webhooks.userId, userId)))
		.limit(1);
	return hook ?? null;
}

export async function listWebhooks(env: CloudflareEnv, userId: string) {
	const db = getDb(env);
	const rows = await db
		.select()
		.from(webhooks)
		.where(eq(webhooks.userId, userId))
		.orderBy(desc(webhooks.createdAt));

	// One grouped query gives every endpoint its delivery health without an N+1.
	const stats = await db
		.select({
			webhookId: webhookDeliveries.webhookId,
			status: webhookDeliveries.status,
			total: count(),
			lastAttemptAt: max(webhookDeliveries.lastAttemptAt),
		})
		.from(webhookDeliveries)
		.groupBy(webhookDeliveries.webhookId, webhookDeliveries.status);

	return NextResponse.json({
		webhooks: rows.map((w) => ({
			id: w.id,
			url: w.url,
			description: w.description,
			events: parseWebhookEvents(w.events),
			enabled: w.enabled,
			maxAttempts: w.maxAttempts,
			createdAt: w.createdAt,
			stats: summariseDeliveryStats(stats, w.id),
		})),
	});
}

export async function createWebhook(env: CloudflareEnv, userId: string, request: Request) {
	let body: unknown;
	try {
		body = await readJsonBody(request, 16 * 1024);
	} catch (error) {
		const status = error instanceof RequestBodyTooLargeError ? 413 : 400;
		return NextResponse.json({ error: "Invalid webhook request" }, { status });
	}
	const parsed = webhookSchema.safeParse(body);
	if (!parsed.success) {
		return NextResponse.json({ error: parsed.error.flatten() }, { status: 400 });
	}

	const secret = newId("whsec");
	const id = newId("wh");
	await getDb(env).insert(webhooks).values({
		id,
		userId,
		url: parsed.data.url,
		description: parsed.data.description?.trim() || null,
		secret,
		events: JSON.stringify(parsed.data.events),
		enabled: true,
		maxAttempts: parsed.data.maxAttempts,
	});

	return NextResponse.json({ id, url: parsed.data.url, secret, events: parsed.data.events }, { headers: secretHeaders });
}

export async function getWebhook(env: CloudflareEnv, userId: string, id: string) {
	const hook = await findOwnedWebhook(env, userId, id);
	if (!hook) return notFound();
	return NextResponse.json({
		webhook: {
			id: hook.id,
			url: hook.url,
			description: hook.description,
			events: parseWebhookEvents(hook.events),
			enabled: hook.enabled,
			maxAttempts: hook.maxAttempts,
			createdAt: hook.createdAt,
		},
	});
}

export async function updateWebhook(env: CloudflareEnv, userId: string, id: string, request: Request) {
	const hook = await findOwnedWebhook(env, userId, id);
	if (!hook) return notFound();

	const parsed = webhookUpdateSchema.safeParse(await request.json().catch(() => null));
	if (!parsed.success) {
		return NextResponse.json({ error: parsed.error.flatten() }, { status: 400 });
	}

	const updates: Partial<typeof webhooks.$inferInsert> = {};
	if (parsed.data.url !== undefined) updates.url = parsed.data.url;
	if (parsed.data.description !== undefined) updates.description = parsed.data.description?.trim() || null;
	if (parsed.data.events !== undefined) updates.events = JSON.stringify(parsed.data.events);
	if (parsed.data.enabled !== undefined) updates.enabled = parsed.data.enabled;
	if (parsed.data.maxAttempts !== undefined) updates.maxAttempts = parsed.data.maxAttempts;
	const secret = parsed.data.rotateSecret ? newId("whsec") : null;
	if (secret) updates.secret = secret;

	if (Object.keys(updates).length === 0) {
		return NextResponse.json({ error: "No changes provided" }, { status: 400 });
	}

	await getDb(env).update(webhooks).set(updates).where(eq(webhooks.id, id));
	return NextResponse.json({ ok: true, ...(secret ? { secret } : {}) }, { headers: secretHeaders });
}

export async function deleteWebhook(env: CloudflareEnv, userId: string, id: string) {
	if (!(await findOwnedWebhook(env, userId, id))) return notFound();
	// Deliveries cascade with the webhook row.
	await getDb(env).delete(webhooks).where(eq(webhooks.id, id));
	return NextResponse.json({ ok: true });
}

export async function listWebhookDeliveries(env: CloudflareEnv, userId: string, id: string, request: Request) {
	const hook = await findOwnedWebhook(env, userId, id);
	if (!hook) return notFound();

	const url = new URL(request.url);
	const limit = pageLimit(url.searchParams.get("limit"), 25, 100);
	const status = url.searchParams.get("status");

	const rows = await getDb(env)
		.select()
		.from(webhookDeliveries)
		.where(eq(webhookDeliveries.webhookId, id))
		.orderBy(desc(webhookDeliveries.createdAt))
		.limit(Number.isFinite(limit) && limit > 0 ? limit : 25);

	const filtered = status ? rows.filter((row) => row.status === status) : rows;

	return NextResponse.json({
		deliveries: filtered.map((row) => ({
			id: row.id,
			eventType: row.eventType,
			status: row.status,
			attempts: row.attempts,
			maxAttempts: hook.maxAttempts,
			responseStatus: row.responseStatus,
			error: row.error,
			durationMs: row.durationMs,
			lastAttemptAt: row.lastAttemptAt,
			nextRetryAt: row.nextRetryAt,
			createdAt: row.createdAt,
			payload: row.payload.slice(0, MAX_PAYLOAD_PREVIEW),
		})),
	});
}

export async function testWebhook(env: CloudflareEnv, userId: string, id: string) {
	const hook = await findOwnedWebhook(env, userId, id);
	if (!hook) return notFound();
	return NextResponse.json(await sendTestDelivery(env, hook));
}

export async function retryWebhookDelivery(env: CloudflareEnv, userId: string, id: string, deliveryId: string) {
	if (!(await findOwnedWebhook(env, userId, id))) return notFound();
	const result = await runDelivery(env, deliveryId, { userId });
	if (!result) return NextResponse.json({ error: "Delivery not found" }, { status: 404 });
	return NextResponse.json({ status: result.status });
}
