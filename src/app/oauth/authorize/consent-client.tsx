"use client";

import { useState } from "react";
import { AuthShell } from "@/components/auth/auth-shell";
import { ShieldCheck } from "@/components/icons";
import { useLanguage } from "@/components/language-provider";
import { MCP_KEY_SCOPES } from "@/components/settings/api-keys-settings-utils";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { SelectAllCheckbox } from "@/components/ui/select-all-checkbox";

type ConsentProps = {
	params: Record<string, string>;
	problem: string | null;
	signedIn: boolean;
	clientName: string;
	redirectHost: string;
	requestedScopes: string[];
	mailboxes: { id: string; address: string; name: string }[];
};

export function ConsentClient({ params, problem, signedIn, clientName, redirectHost, requestedScopes, mailboxes }: ConsentProps) {
	const { t } = useLanguage();
	const [scopes, setScopes] = useState<string[]>(requestedScopes.length ? requestedScopes : ["mcp:read"]);
	const [mailboxIds, setMailboxIds] = useState<string[]>(mailboxes.length === 1 ? [mailboxes[0]!.id] : []);
	const [busy, setBusy] = useState(false);
	const [error, setError] = useState<string | null>(null);

	if (problem) {
		return <AuthShell icon={ShieldCheck} title={t("oauth.invalid")} description={problem}><span /></AuthShell>;
	}
	if (!signedIn) {
		return (
			<AuthShell icon={ShieldCheck} title={t("oauth.signInTitle")} description={t("oauth.signInDescription")}>
				<div className="flex flex-wrap gap-2">
					<Button asChild><a href="/login" target="_blank" rel="noopener">{t("auth.signIn")}</a></Button>
					<Button type="button" variant="outline" onClick={() => window.location.reload()}>{t("oauth.reload")}</Button>
				</div>
			</AuthShell>
		);
	}

	const needsMailbox = scopes.some((scope) => !scope.startsWith("mcp:calendar-"));
	const canAllow = scopes.length > 0 && (!needsMailbox || mailboxIds.length > 0);

	async function decide(decision: "allow" | "deny") {
		setBusy(true);
		setError(null);
		try {
			const response = await fetch("/api/oauth/authorize", {
				method: "POST",
				credentials: "same-origin",
				headers: { "Content-Type": "application/json" },
				body: JSON.stringify({ params, decision, scopes, mailboxIds }),
			});
			const data = (await response.json().catch(() => ({}))) as { redirect?: string; error?: string };
			if (data.redirect) {
				window.location.assign(data.redirect);
				return;
			}
			setError(data.error ?? t("oauth.error"));
		} catch {
			setError(t("oauth.error"));
		}
		setBusy(false);
	}

	return (
		<AuthShell icon={ShieldCheck} title={t("oauth.title", { client: clientName })} description={t("oauth.description", { client: clientName, host: redirectHost })}>
			<form className="space-y-5" onSubmit={(event) => { event.preventDefault(); void decide("allow"); }}>
				<fieldset className="space-y-1">
					<legend className="text-sm font-medium">{t("apiKeys.allowedMailboxes")}</legend>
					{mailboxes.length > 1 && <SelectAllCheckbox ids={mailboxes.map((mailbox) => mailbox.id)} selected={mailboxIds} onChange={setMailboxIds} label={t("drive.selectAll")} className="py-1" />}
					{mailboxes.length === 0 ? <p className="text-sm text-neutral-500">{t("apiKeys.noMailboxes")}</p> : mailboxes.map((mailbox) => (
						<label key={mailbox.id} className="flex items-center gap-3 py-1 text-sm">
							<Checkbox checked={mailboxIds.includes(mailbox.id)} onChange={(event) => setMailboxIds((current) => event.target.checked ? [...current, mailbox.id] : current.filter((id) => id !== mailbox.id))} />
							<span className="min-w-0 truncate">{mailbox.address}</span>
						</label>
					))}
				</fieldset>
				<fieldset className="space-y-1">
					<legend className="text-sm font-medium">{t("apiKeys.permissions")}</legend>
					{MCP_KEY_SCOPES.map((scope) => (
						<label key={scope.value} className="flex items-start gap-3 py-1.5 text-sm">
							<Checkbox checked={scopes.includes(scope.value)} onChange={(event) => setScopes((current) => event.target.checked ? [...current, scope.value] : current.filter((item) => item !== scope.value))} />
							<span><strong>{t(scope.labelKey)}</strong><span className="block text-neutral-500">{t(scope.descriptionKey)}</span></span>
						</label>
					))}
				</fieldset>
				<p className="text-xs leading-5 text-neutral-500">{t("oauth.note")}</p>
				{error && <p role="alert" className="text-sm text-red-600">{error}</p>}
				<div className="flex flex-wrap gap-2">
					<Button type="submit" disabled={busy || !canAllow}>{t("oauth.allow")}</Button>
					<Button type="button" variant="outline" disabled={busy} onClick={() => void decide("deny")}>{t("oauth.deny")}</Button>
				</div>
			</form>
		</AuthShell>
	);
}
