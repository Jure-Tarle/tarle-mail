import { and, eq } from "drizzle-orm";
import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { routingRules } from "@/db/schema";
import { newId } from "@/lib/ids";
import { domainRoutingRuleSchema } from "@/lib/validators";
import { denyUnlessSession, readJson, type DomainAdminContext } from "./admin-context";
import { assertAdminRuleMailbox, getAdminDomain, listAdminDomainMailboxes, listAdminRoutingDomains, listDomainRules, toRuleColumns } from "./routing-rules";

/**
 * Domain-scope routing rules behind `/api/routing-rules/domain/*` and `/api/v1/admin/routing-rules/*`.
 * Permission is `getAdminDomain`: the caller must manage domains and the domain must be theirs or their
 * creator's. A catch-all is an ordinary domain rule whose `matchValue` is `*` (`src/lib/email/routing.ts`).
 */

const noPermission = () => NextResponse.json({ error: "Domain management permission is required" }, { status: 403 });

export async function listRules(ctx: DomainAdminContext, searchParams: URLSearchParams) {
	const db = getDb(ctx.env);
	if (searchParams.get("list") === "true") {
		const domains = await listAdminRoutingDomains(db, ctx.user);
		if (!domains) return noPermission();
		return NextResponse.json({ domains });
	}
	const domainId = searchParams.get("domainId");
	if (!domainId) {
		return NextResponse.json({ error: "domainId is required" }, { status: 400 });
	}

	const adminDomain = await getAdminDomain(db, ctx.user, domainId);
	if (!adminDomain) return noPermission();

	return NextResponse.json({
		rules: await listDomainRules(db, domainId),
		mailboxes: await listAdminDomainMailboxes(db, domainId),
	});
}

export async function createRule(ctx: DomainAdminContext) {
	const denied = denyUnlessSession(ctx);
	if (denied) return denied;
	const parsed = domainRoutingRuleSchema.safeParse(await readJson(ctx.request));
	if (!parsed.success) {
		return NextResponse.json({ error: parsed.error.flatten() }, { status: 400 });
	}

	const db = getDb(ctx.env);
	const adminDomain = await getAdminDomain(db, ctx.user, parsed.data.domainId);
	if (!adminDomain) return noPermission();

	const destinationAllowed = parsed.data.mailboxId
		? await assertAdminRuleMailbox(db, parsed.data.mailboxId, parsed.data.domainId)
		: true;
	if (!destinationAllowed) {
		return NextResponse.json({ error: "Mailbox access is required for the destination" }, { status: 403 });
	}

	const id = newId("rule");
	await db.insert(routingRules).values({
		id,
		userId: ctx.user.id,
		domainId: parsed.data.domainId,
		...toRuleColumns(parsed.data),
	});

	return NextResponse.json({ id });
}

/** Loads a domain-scope rule the caller is allowed to administer. */
async function loadRule(ctx: DomainAdminContext, id: string) {
	const denied = denyUnlessSession(ctx);
	if (denied) return { error: denied } as const;
	const db = getDb(ctx.env);
	const [rule] = await db
		.select()
		.from(routingRules)
		.where(and(eq(routingRules.id, id), eq(routingRules.scope, "domain")))
		.limit(1);
	if (!rule) {
		return { error: NextResponse.json({ error: "Rule not found" }, { status: 404 }) } as const;
	}

	const adminDomain = await getAdminDomain(db, ctx.user, rule.domainId);
	if (!adminDomain) return { error: noPermission() } as const;

	return { db, rule, error: null } as const;
}

export async function updateRule(ctx: DomainAdminContext, id: string) {
	const loaded = await loadRule(ctx, id);
	if (loaded.error) return loaded.error;

	const body = ((await readJson(ctx.request)) ?? {}) as Record<string, unknown>;
	// The rule's own domain always wins, so a request cannot move a rule to another domain.
	const parsed = domainRoutingRuleSchema.safeParse({ ...body, domainId: loaded.rule.domainId });
	if (!parsed.success) {
		return NextResponse.json({ error: parsed.error.flatten() }, { status: 400 });
	}

	const destinationAllowed = parsed.data.mailboxId
		? await assertAdminRuleMailbox(loaded.db, parsed.data.mailboxId, loaded.rule.domainId)
		: true;
	if (!destinationAllowed) {
		return NextResponse.json({ error: "Mailbox access is required for the destination" }, { status: 403 });
	}

	await loaded.db.update(routingRules).set(toRuleColumns(parsed.data)).where(eq(routingRules.id, id));
	return NextResponse.json({ ok: true });
}

export async function deleteRule(ctx: DomainAdminContext, id: string) {
	const loaded = await loadRule(ctx, id);
	if (loaded.error) return loaded.error;

	await loaded.db.delete(routingRules).where(eq(routingRules.id, id));
	return NextResponse.json({ ok: true });
}
