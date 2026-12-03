"use client";

import { useEffect, useLayoutEffect, useRef, useState, useSyncExternalStore } from "react";
import { createPortal } from "react-dom";
import { LoaderCircle, Mic, Sparkles, Square, Undo2, X } from "@/components/icons";
import { useLanguage } from "@/components/language-provider";
import { Tooltip } from "@/components/ui/tooltip";
import { DictationWaveform } from "@/components/agent/dictation-waveform";
import { isDictationSupported, useDictation } from "@/components/agent/use-dictation";
import { authFetch } from "@/lib/auth/client";
import { cn } from "@/lib/utils";
import { composerBodyText, replaceComposerBody } from "./ai-write-utils";
import { htmlToPlainText } from "./rich-text-utils";

type Mode = "write" | "revise";

const subscribeNothing = () => () => {};
const WIDTH = 400;
const MARGIN = 16;
const GAP = 8;

/** Quick revisions that run with one tap; the label is also the instruction. */
const QUICK_REVISIONS = ["compose.ai.quick.shorter", "compose.ai.quick.friendlier", "compose.ai.quick.formal", "compose.ai.quick.fix"] as const;

/**
 * The assistant in the composer: say or type what the email should say and it writes the body, or
 * revises what is already there. The signature stays; one tap undoes the change.
 */
export function ComposeAiWriter({ html, subject, quotedHtml, mailboxId, disabled, onApply }: {
	html: string;
	subject: string;
	quotedHtml: string | null;
	mailboxId: string | undefined;
	disabled?: boolean;
	onApply: (next: { html: string; subject: string | null }) => void;
}) {
	const { t, locale } = useLanguage();
	const [open, setOpen] = useState(false);
	const [instruction, setInstruction] = useState("");
	const [running, setRunning] = useState<Mode | null>(null);
	const [error, setError] = useState<string | null>(null);
	const [undo, setUndo] = useState<{ html: string; subject: string } | null>(null);
	const container = useRef<HTMLDivElement>(null);
	const input = useRef<HTMLTextAreaElement>(null);
	const panel = useRef<HTMLDivElement>(null);
	const request = useRef<AbortController | null>(null);
	const [placement, setPlacement] = useState<{ left: number; bottom: number; width: number } | null>(null);
	const dictationSupported = useSyncExternalStore(subscribeNothing, isDictationSupported, () => false);
	const dictation = useDictation({
		language: locale,
		onText: (text) => {
			setError(null);
			setInstruction((current) => (current.trim() ? `${current.trimEnd()} ${text}` : text));
			requestAnimationFrame(() => input.current?.focus());
		},
		onError: (message) => setError(message === "microphone" ? t("agent.dictation.noMicrophone") : message),
	});
	const hasText = composerBodyText(html).trim().length > 0;

	// The toolbar clips its overflow, so the panel lives in a portal, placed above the button.
	useLayoutEffect(() => {
		if (!open) return;
		function place() {
			const rect = container.current?.getBoundingClientRect();
			if (!rect) return;
			const width = Math.min(WIDTH, window.innerWidth - MARGIN * 2);
			const left = Math.max(MARGIN, Math.min(rect.left, window.innerWidth - width - MARGIN));
			setPlacement({ left, bottom: window.innerHeight - rect.top + GAP, width });
		}
		place();
		window.addEventListener("resize", place);
		window.addEventListener("scroll", place, true);
		return () => {
			window.removeEventListener("resize", place);
			window.removeEventListener("scroll", place, true);
		};
	}, [open]);

	// A tap outside the button and the panel closes it, unless a request is running.
	useEffect(() => {
		if (!open || running) return;
		function onPointerDown(event: PointerEvent) {
			const target = event.target as Node;
			if (!container.current?.contains(target) && !panel.current?.contains(target)) setOpen(false);
		}
		document.addEventListener("pointerdown", onPointerDown);
		return () => document.removeEventListener("pointerdown", onPointerDown);
	}, [open, running]);

	async function run(mode: Mode, text = instruction) {
		if (!mailboxId || !text.trim() || running) return;
		setRunning(mode);
		setError(null);
		const controller = new AbortController();
		request.current = controller;
		try {
			const response = await authFetch("/api/agent/compose", {
				method: "POST",
				headers: { "Content-Type": "application/json" },
				body: JSON.stringify({
					mailboxId,
					mode,
					instruction: text.trim(),
					body: composerBodyText(html).slice(0, 20_000),
					subject: subject.slice(0, 500),
					context: htmlToPlainText(quotedHtml).slice(0, 12_000),
				}),
				signal: controller.signal,
			});
			const data = (await response.json().catch(() => ({}))) as { body?: string; subject?: string | null; error?: string };
			if (!response.ok || !data.body) throw new Error(data.error || t("compose.ai.failed"));
			setUndo({ html, subject });
			onApply({ html: replaceComposerBody(html, data.body), subject: data.subject ?? null });
			setInstruction("");
		} catch (cause) {
			if (controller.signal.aborted) return;
			setError(cause instanceof Error ? cause.message : t("compose.ai.failed"));
		} finally {
			if (request.current === controller) request.current = null;
			setRunning(null);
		}
	}

	const busy = running !== null || dictation.state === "transcribing";
	const recording = dictation.state === "recording";

	return (
		<div ref={container} className="relative">
			<Tooltip label={t("compose.ai.button")}>
				<button
					type="button"
					aria-label={t("compose.ai.button")}
					aria-haspopup="dialog"
					aria-expanded={open}
					onClick={() => { setOpen((current) => !current); setError(null); requestAnimationFrame(() => input.current?.focus()); }}
					disabled={disabled || !mailboxId}
					className={cn(
						"rounded-md p-1.5 hover:bg-neutral-100 disabled:pointer-events-none disabled:opacity-50 max-md:px-2",
						open ? "text-blue-600 hover:text-blue-700" : "text-neutral-500 hover:text-neutral-900",
					)}
				>
					<Sparkles className="h-4 w-4" />
				</button>
			</Tooltip>
			{open && typeof document !== "undefined" && createPortal(
				<div
					ref={panel}
					role="dialog"
					aria-label={t("compose.ai.title")}
					onKeyDown={(event) => {
						if (event.key !== "Escape") return;
						// Escape closes this panel only, not the composer around it.
						event.stopPropagation();
						event.preventDefault();
						request.current?.abort();
						if (recording) dictation.cancel();
						setOpen(false);
						container.current?.querySelector<HTMLElement>("[aria-expanded]")?.focus();
					}}
					style={{ left: placement?.left ?? 0, bottom: placement?.bottom ?? 0, width: placement?.width, visibility: placement ? "visible" : "hidden" }}
					className="fixed z-[100] max-h-[calc(100dvh-2rem)] overflow-y-auto rounded-2xl border border-neutral-200 bg-white p-3 shadow-xl"
				>
					<div className="mb-2 flex items-center justify-between gap-2">
						<p className="flex items-center gap-1.5 text-sm font-medium text-neutral-900"><Sparkles className="h-4 w-4 text-blue-600" aria-hidden="true" />{t("compose.ai.title")}</p>
						<button type="button" onClick={() => setOpen(false)} className="rounded-full p-1 text-neutral-500 hover:bg-neutral-100 hover:text-neutral-900" aria-label={t("compose.ai.close")}><X className="h-4 w-4" /></button>
					</div>
					<div className="relative">
						<textarea
							ref={input}
							rows={3}
							value={instruction}
							onChange={(event) => setInstruction(event.target.value)}
							onKeyDown={(event) => {
								if (event.key !== "Enter" || event.shiftKey || event.nativeEvent.isComposing) return;
								event.preventDefault();
								void run(hasText ? "revise" : "write");
							}}
							disabled={busy}
							maxLength={4_000}
							placeholder={hasText ? t("compose.ai.revisePlaceholder") : t("compose.ai.writePlaceholder")}
							aria-label={t("compose.ai.instruction")}
							className={`block w-full resize-none rounded-xl bg-neutral-100 px-3 py-2.5 pr-11 text-sm leading-5 outline-none focus:ring-2 focus:ring-blue-600/40 disabled:opacity-60 ${recording ? "text-transparent placeholder:text-transparent" : "text-neutral-900 placeholder:text-neutral-500"}`}
						/>
						{recording && dictation.stream && <DictationWaveform stream={dictation.stream} className="pointer-events-none absolute inset-y-0 left-3 right-11 my-auto overflow-hidden" />}
						{dictationSupported && (
							<button
								type="button"
								onClick={() => { setError(null); dictation.toggle(); }}
								disabled={running !== null || dictation.state === "transcribing"}
								aria-pressed={recording}
								aria-label={recording ? t("agent.dictation.stop") : dictation.state === "transcribing" ? t("agent.dictation.transcribing") : t("agent.dictation.start")}
								title={recording ? t("agent.dictation.stop") : t("agent.dictation.start")}
								className={cn(
									"absolute bottom-2 right-2 flex h-8 w-8 items-center justify-center rounded-full transition-colors disabled:opacity-50",
									recording ? "bg-red-600 text-white hover:bg-red-700" : "text-neutral-600 hover:bg-neutral-200 hover:text-neutral-900",
								)}
							>
								{dictation.state === "transcribing" ? <LoaderCircle className="h-4 w-4 animate-spin" /> : recording ? <Square className="h-3.5 w-3.5 fill-current" /> : <Mic className="h-4 w-4" />}
							</button>
						)}
					</div>
					{recording && <p role="status" className="sr-only">{t("agent.dictation.recording")}</p>}
					{error && <p role="alert" className="mt-1.5 text-xs text-red-600">{error}</p>}
					{hasText && (
						<div className="mt-2 flex flex-wrap gap-1.5" role="group" aria-label={t("compose.ai.quickLabel")}>
							{QUICK_REVISIONS.map((key) => (
								<button key={key} type="button" disabled={busy} onClick={() => void run("revise", t(key))} className="rounded-full bg-neutral-100 px-2.5 py-1 text-xs font-medium text-neutral-700 hover:bg-neutral-200 disabled:opacity-50">
									{t(key)}
								</button>
							))}
						</div>
					)}
					<div className="mt-3 flex items-center justify-between gap-2">
						<div className="min-w-0">
							{undo && !running && (
								<button type="button" onClick={() => { onApply({ html: undo.html, subject: undo.subject }); setUndo(null); }} className="flex items-center gap-1.5 rounded-full px-2 py-1 text-xs font-medium text-blue-700 hover:bg-blue-50">
									<Undo2 className="h-3.5 w-3.5" aria-hidden="true" />{t("compose.ai.undo")}
								</button>
							)}
						</div>
						<div className="flex shrink-0 items-center gap-2">
							{hasText && (
								<button type="button" disabled={busy || !instruction.trim()} onClick={() => void run("write")} className="rounded-full px-3 py-1.5 text-sm font-medium text-neutral-700 hover:bg-neutral-100 disabled:opacity-50">
									{running === "write" ? t("compose.ai.writing") : t("compose.ai.writeNew")}
								</button>
							)}
							<button
								type="button"
								disabled={busy || !instruction.trim()}
								onClick={() => void run(hasText ? "revise" : "write")}
								className="flex items-center gap-1.5 rounded-full bg-blue-600 px-3.5 py-1.5 text-sm font-medium text-white hover:bg-blue-700 disabled:opacity-50"
							>
								{running && <LoaderCircle className="h-3.5 w-3.5 animate-spin" aria-hidden="true" />}
								{running ? t("compose.ai.writing") : hasText ? t("compose.ai.revise") : t("compose.ai.write")}
							</button>
						</div>
					</div>
				</div>,
				document.body,
			)}
		</div>
	);
}
