import { eq } from "drizzle-orm";
import { NextResponse } from "next/server";
import { getDb } from "@/db";
import { domains, mailboxes, users } from "@/db/schema";
import { createAccountResponse } from "@/app/api/accounts/create";
import { AccountSecurityChangedError, PasskeyOnlyPasswordError, selectAccountById, updateAccountCredentials } from "@/app/api/accounts/[id]/utils";
import { accountListItemFromUser, listAccountsForAdmin } from "@/app/api/accounts/utils";
import { deleteAccounts, restoreAccount } from "@/lib/accounts/deletion";
import { canManageUserAccount, canManageUsers, isPrimaryAdmin } from "@/lib/auth/admin";
import { hasPasswordHash } from "@/lib/auth/password";
import { deleteUserSessions } from "@/lib/auth/session";
import { getPublicOrigin } from "@/lib/auth/webauthn/config";
import { authorizeSecurityChange } from "@/lib/auth/webauthn/authorize";
import { bumpSecurityVersion, consumeStepUpGrant, createEnrollmentGrant, type StepUpBinding } from "@/lib/auth/webauthn/grants";
import { authError } from "@/lib/http/auth-error";
import { readJsonBody } from "@/lib/http/request";
import { getLicenseEntitlements } from "@/lib/licenses/service";
import { getAccountSeatError, countUsedAccountSeats } from "@/lib/licenses/seats";
import { createAuditLog } from "@/lib/mailboxes/audit";
import { resolveMailboxLimits } from "@/lib/mailboxes/storage-limits";
import { getDefaultMailboxLimits, getMailboxStorageUsedByOwner, getStorageUsageByUser } from "@/lib/mailboxes/storage-usage";
import { createUserAccountSchema, updateManagedAccountSchema } from "@/lib/validators";

/**
 * Account administration behind both the web routes (`/api/accounts/**`) and the native app routes
 * (`/api/v1/admin/accounts/**`). Callers have already authenticated an admin and checked the account
 * licence (`teamAdminError`); permissions, validation, audit entries and stored results live here.
 */
export type AdminActor = typeof users.$inferSelect;

/** Where a step-up proof comes from: a browser session (web) or the device key (native app). */
export type StepUpProof = { kind: "session"; sessionToken: string | undefined } | { kind: "key"; keyId: string };

const stepUpBinding = (proof: StepUpProof): StepUpBinding | null =>
	proof.kind === "key" ? { keyId: proof.keyId } : proof.sessionToken ? { sessionToken: proof.sessionToken } : null;

export async function listAccounts(env: CloudflareEnv) {
	const rows = await listAccountsForAdmin(getDb(env));
	const [{ accountSeatLimit }, seatsUsed, storageByUser] = await Promise.all([getLicenseEntitlements(env), countUsedAccountSeats(env), getStorageUsageByUser(env)]);
	return NextResponse.json({
		// No per-account limit exists; the figure is the mail and Drive bytes the account holds, as on the usage page.
		accounts: rows.map((row) => {
			const stored = storageByUser.get(row.id);
			return { ...accountListItemFromUser(row), storageUsedBytes: (stored?.mailBytes ?? 0) + (stored?.driveBytes ?? 0) };
		}),
		seats: { limit: accountSeatLimit, used: seatsUsed },
	});
}

export async function createAccount(env: CloudflareEnv, actor: AdminActor, request: Request) {
	const parsed = createUserAccountSchema.safeParse(await request.json().catch(() => null));
	if (!parsed.success) {
		return NextResponse.json({ error: parsed.error.flatten() }, { status: 400 });
	}
	if (!canManageUsers(actor)) {
		return NextResponse.json({ error: "You do not have permission to manage users" }, { status: 403 });
	}
	if (parsed.data.role === "admin" && !isPrimaryAdmin(actor)) {
		return NextResponse.json({ error: "Only the primary admin can create admin accounts" }, { status: 403 });
	}
	return createAccountResponse(env, actor, parsed.data);
}

export async function removeAccounts(env: CloudflareEnv, actor: AdminActor, request: Request) {
	const body = (await request.json().catch(() => null)) as { ids?: unknown; transferToId?: unknown } | null;
	const ids = Array.isArray(body?.ids) ? body.ids.filter((id): id is string => typeof id === "string" && !!id) : [];
	const transferToId = typeof body?.transferToId === "string" ? body.transferToId : null;
	const result = await deleteAccounts(env, actor, { ids, transferToId });
	if (!result.ok) return NextResponse.json({ error: result.error }, { status: result.status });
	return NextResponse.json({ ok: true, deleted: result.deleted });
}

export async function restoreAccountById(env: CloudflareEnv, actor: AdminActor, id: string) {
	const result = await restoreAccount(env, actor, id);
	if (!result.ok) return NextResponse.json({ error: result.error }, { status: result.status });
	return NextResponse.json({ ok: true });
}

export async function getAccount(env: CloudflareEnv, actor: AdminActor, id: string) {
	const account = await selectAccountById(getDb(env), id);
	if (!account) {
		return NextResponse.json({ error: "Account not found" }, { status: 404 });
	}
	return NextResponse.json({
		account: {
			id: account.id,
			email: account.email,
			name: account.name,
			role: account.role,
			isPrimaryAdmin: account.isPrimaryAdmin,
			disabled: account.disabled,
			canManageMailboxes: account.canManageMailboxes,
			canManageDomains: account.canManageDomains,
			canManageUsers: account.canManageUsers,
			calendarEnabled: account.calendarEnabled,
			driveEnabled: account.driveEnabled,
			forwardingEmail: account.forwardingEmail,
			canForwardEmail: (await getLicenseEntitlements(env)).canForwardEmail,
			hasAvatar: !!account.avatarKey,
			passwordSet: hasPasswordHash(account.passwordHash),
			editable: canManageUserAccount(actor, account),
			canChangeRole: isPrimaryAdmin(actor),
			canTransferPrimary: isPrimaryAdmin(actor) && !account.isPrimaryAdmin && !account.disabled,
		},
	});
}

/**
 * The mailboxes of an account: the admin's own, or those of an account they may manage. Besides the address the
 * list carries `type`, `storageUsedBytes` and the effective `storageLimitBytes` and `dailySendLimit` (the mailbox's
 * own value, else the admin default; `null` means unlimited).
 */
export async function listAccountMailboxes(env: CloudflareEnv, actor: AdminActor, id: string) {
	const db = getDb(env);
	const account = await selectAccountById(db, id);
	if (!account || (account.id !== actor.id && !canManageUserAccount(actor, account))) {
		return NextResponse.json({ error: "Account not found" }, { status: 404 });
	}
	const [rows, usedByMailbox, defaults] = await Promise.all([
		db.select({
			id: mailboxes.id,
			localPart: mailboxes.localPart,
			displayName: mailboxes.displayName,
			domainId: mailboxes.domainId,
			hostname: domains.hostname,
			type: mailboxes.type,
			storageLimitBytes: mailboxes.storageLimitBytes,
			dailySendLimit: mailboxes.dailySendLimit,
		}).from(mailboxes).innerJoin(domains, eq(mailboxes.domainId, domains.id)).where(eq(mailboxes.userId, id)),
		getMailboxStorageUsedByOwner(env, id),
		getDefaultMailboxLimits(env),
	]);
	return NextResponse.json({
		mailboxes: rows.map(({ storageLimitBytes, dailySendLimit, ...mailbox }) => {
			const limits = resolveMailboxLimits({ storageLimitBytes, dailySendLimit }, defaults);
			return { ...mailbox, storageUsedBytes: usedByMailbox.get(mailbox.id) ?? 0, storageLimitBytes: limits.storageBytes, dailySendLimit: limits.dailySend };
		}),
	});
}

export async function updateAccount(env: CloudflareEnv, actor: AdminActor, id: string, request: Request, proof: StepUpProof) {
	const db = getDb(env);
	const account = await selectAccountById(db, id);
	if (!account) {
		return NextResponse.json({ error: "Account not found" }, { status: 404 });
	}
	if (account.deletedAt) {
		return NextResponse.json({ error: "This account is deleted. Restore it first" }, { status: 409 });
	}
	const actorIsPrimary = isPrimaryAdmin(actor);
	if (!actorIsPrimary && !canManageUsers(actor)) {
		return NextResponse.json({ error: "You do not have permission to manage users" }, { status: 403 });
	}
	// Admins without the primary role can only manage plain user accounts.
	if (!canManageUserAccount(actor, account)) {
		return NextResponse.json({ error: "Only the primary admin can manage admin accounts" }, { status: 403 });
	}
	const parsed = updateManagedAccountSchema.safeParse(await request.json().catch(() => null));
	if (!parsed.success) return NextResponse.json({ error: parsed.error.flatten() }, { status: 400 });
	if (!actorIsPrimary && parsed.data.role !== account.role) {
		return NextResponse.json({ error: "Only the primary admin can change roles" }, { status: 403 });
	}
	const canForwardEmail = (await getLicenseEntitlements(env)).canForwardEmail;
	if (!canForwardEmail && parsed.data.forwardingEmail && parsed.data.forwardingEmail !== account.forwardingEmail) {
		return NextResponse.json({ error: "A Pro or Team license is required for email forwarding" }, { status: 403 });
	}
	if (account.disabled && !parsed.data.disabled) {
		const seatError = await getAccountSeatError(env);
		if (seatError) return NextResponse.json({ error: seatError }, { status: 403 });
	}
	// A passkey-only account must be recovered through a passkey enrolment link,
	// not by silently giving it a password that bypasses its recovery policy.
	if (parsed.data.password && !hasPasswordHash(account.passwordHash)) {
		return authError("passkey_only_password", 409);
	}
	if (parsed.data.password) {
		const binding = stepUpBinding(proof);
		if (!parsed.data.stepUpToken || !binding || !(await consumeStepUpGrant(env, {
			...binding,
			token: parsed.data.stepUpToken,
			userId: actor.id,
			action: "admin.password_reset",
			targetUserId: id,
		}))) {
			return authError("verification_required", 401);
		}
	}
	try {
		await updateAccountCredentials(db, id, { name: parsed.data.name, password: parsed.data.password ?? null });
	} catch (error) {
		if (error instanceof PasskeyOnlyPasswordError) {
			return authError("passkey_only_password", 409);
		}
		if (error instanceof AccountSecurityChangedError) {
			return authError("action_conflict", 409);
		}
		throw error;
	}
	// A password set by an admin is a reset: whoever held the old one is signed out.
	if (parsed.data.password) {
		await deleteUserSessions(env, id);
		await createAuditLog(env, {
			actorUserId: actor.id,
			targetUserId: id,
			action: "auth.admin_password_reset",
			metadata: { ipAddress: request.headers.get("cf-connecting-ip") ?? "unknown" },
		});
	}
	// The primary admin always stays an enabled admin; only a transfer can move the role.
	const role = account.isPrimaryAdmin ? "admin" : actorIsPrimary ? parsed.data.role : account.role;
	const disabled = account.isPrimaryAdmin ? false : parsed.data.disabled;
	await db.update(users).set({
		role,
		disabled,
		canManageMailboxes: parsed.data.canManageMailboxes,
		...(actorIsPrimary && parsed.data.canManageDomains !== undefined ? { canManageDomains: parsed.data.canManageDomains } : {}),
		...(actorIsPrimary && parsed.data.canManageUsers !== undefined ? { canManageUsers: parsed.data.canManageUsers } : {}),
		...(parsed.data.calendarEnabled !== undefined ? { calendarEnabled: parsed.data.calendarEnabled } : {}),
		...(parsed.data.driveEnabled !== undefined ? { driveEnabled: parsed.data.driveEnabled } : {}),
		...(parsed.data.forwardingEmail !== undefined ? { forwardingEmail: parsed.data.forwardingEmail } : {}),
	}).where(eq(users.id, id));
	return NextResponse.json({ ok: true });
}

/**
 * Issues a one-time passkey enrolment link for another account. The
 * administrator must re-authenticate first; the link itself can only enrol a
 * credential and never reads mail. The web also takes the password (and code)
 * directly; a native app only spends a step-up grant bound to its device key.
 */
export async function createAccountRecovery(env: CloudflareEnv, actor: AdminActor, id: string, request: Request, proof: StepUpProof) {
	const account = await selectAccountById(getDb(env), id);
	if (!account) return authError("invalid_request", 404);
	if (!isPrimaryAdmin(actor) && !canManageUserAccount(actor, account)) {
		return authError("verification_failed", 403);
	}
	const body = (await readJsonBody(request, 16 * 1024).catch(() => null)) as { password?: string; stepUpToken?: string; code?: string } | null;
	const authorized = proof.kind === "key"
		? !!body?.stepUpToken && await consumeStepUpGrant(env, {
			keyId: proof.keyId,
			token: body.stepUpToken,
			userId: actor.id,
			action: "admin.recovery_link",
			targetUserId: account.id,
		})
		: await authorizeSecurityChange(env, actor, proof.sessionToken, body ?? {}, "admin.recovery_link", { targetUserId: account.id });
	if (!authorized) return authError("verification_required", 401);
	// A new link supersedes old proofs for this account; issue it against the
	// bumped version so the grant remains valid.
	await bumpSecurityVersion(getDb(env), account.id);
	const token = await createEnrollmentGrant(env, { userId: account.id, kind: "admin", createdByUserId: actor.id });
	await createAuditLog(env, {
		actorUserId: actor.id,
		targetUserId: account.id,
		action: "auth.admin_recovery_created",
		metadata: { ipAddress: request.headers.get("cf-connecting-ip") ?? "unknown" },
	});
	const origin = getPublicOrigin(env, request);
	return NextResponse.json(
		{ ok: true, link: `${origin}/setup/passkey?token=${encodeURIComponent(token)}`, expiresInMinutes: 30 },
		{ headers: { "Cache-Control": "no-store" } },
	);
}
