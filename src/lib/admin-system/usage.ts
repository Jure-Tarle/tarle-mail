import { and, desc, gte, lt, sql } from "drizzle-orm";
import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { aiUsage } from "@/db/schema";
import { normalizeBillingDay } from "@/lib/usage/forecast";
import { getUsageOverview } from "@/lib/usage/service";
import { setUsageSettings } from "@/lib/usage/settings";
import { getRequestTimeZone, recentZonedDays } from "@/lib/time/utils";

/** Usage and AI usage handlers behind `/api/admin/usage`, `/api/admin/ai-usage` and their v1 twins. */
const AI_USAGE_PAGE_SIZE = 20;

export async function getUsage(env: CloudflareEnv, request: Request, userTimeZone: string | null) {
	try {
		const overview = await getUsageOverview(env, getRequestTimeZone(request, userTimeZone));
		return NextResponse.json(overview, { headers: { "Cache-Control": "private, max-age=60" } });
	} catch (error) {
		return NextResponse.json({ error: error instanceof Error ? error.message : "Could not load usage" }, { status: 500 });
	}
}

/** Sets the day of the month the Cloudflare subscription renews, which starts each billing period. */
export async function updateUsageSettings(env: CloudflareEnv, request: Request) {
	const body = (await request.json().catch(() => null)) as { billingDay?: unknown } | null;
	const billingDay = body?.billingDay;
	if (typeof billingDay !== "number" || normalizeBillingDay(billingDay) !== billingDay) return NextResponse.json({ error: "billingDay must be a whole number from 1 to 28" }, { status: 400 });
	await setUsageSettings(env.BUCKET, { billingDay });
	return NextResponse.json({ billingDay }, { headers: { "Cache-Control": "no-store" } });
}

export async function getAiUsage(env: CloudflareEnv, request: Request, userTimeZone: string | null) {
	const rawPage = new URL(request.url).searchParams.get("page") ?? "1";
	const page = Number(rawPage);
	if (!Number.isSafeInteger(page) || page < 1 || page > Math.floor(Number.MAX_SAFE_INTEGER / AI_USAGE_PAGE_SIZE)) return NextResponse.json({ error: "Invalid page" }, { status: 400 });
	const db = getDb(env);
	const [totals] = await db.select({
		requests: sql<number>`count(*)`,
		inputTokens: sql<number>`coalesce(sum(${aiUsage.inputTokens}), 0)`,
		outputTokens: sql<number>`coalesce(sum(${aiUsage.outputTokens}), 0)`,
		costUsdMicros: sql<number>`coalesce(sum(${aiUsage.costUsdMicros}), 0)`,
		pricedRequests: sql<number>`count(${aiUsage.costUsdMicros})`,
	}).from(aiUsage);
	const timeZone = getRequestTimeZone(request, userTimeZone);
	const days = recentZonedDays(timeZone, 30);
	// Each boundary uses the offset on that date, including daylight-saving changes.
	const day = sql<string>`CASE ${sql.join(days.map((item) => sql`WHEN ${aiUsage.createdAt} < ${item.end.getTime() / 1000} THEN ${item.date}`), sql` `)} END`;
	const dailyRows = await db.select({
		date: day.as("date"),
		requests: sql<number>`count(*)`,
		inputTokens: sql<number>`coalesce(sum(${aiUsage.inputTokens}), 0)`,
		outputTokens: sql<number>`coalesce(sum(${aiUsage.outputTokens}), 0)`,
	}).from(aiUsage).where(and(gte(aiUsage.createdAt, days[0].start), lt(aiUsage.createdAt, days[days.length - 1].end))).groupBy(sql`1`).orderBy(sql`1`);
	const byDate = new Map(dailyRows.map((row) => [row.date, row]));
	const daily = days.map(({ date }) => byDate.get(date) ?? { date, requests: 0, inputTokens: 0, outputTokens: 0 });
	const rows = await db.select().from(aiUsage).orderBy(desc(aiUsage.createdAt), desc(aiUsage.id)).limit(AI_USAGE_PAGE_SIZE).offset((page - 1) * AI_USAGE_PAGE_SIZE);
	return NextResponse.json({ totals: { ...totals, totalTokens: totals.inputTokens + totals.outputTokens }, daily, timeZone, rows, page, pageSize: AI_USAGE_PAGE_SIZE, totalPages: Math.max(1, Math.ceil(totals.requests / AI_USAGE_PAGE_SIZE)) }, { headers: { "Cache-Control": "no-store" } });
}
