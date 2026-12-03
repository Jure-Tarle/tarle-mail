import { eq } from "drizzle-orm";
import { getDb } from "@/db";
import { appSettings } from "@/db/schema";
import type { AgentProviderConfig, AgentProviderPreset, AgentProviderPublicConfig } from "./provider-types";
import { AGENT_SETTINGS_ID, DEFAULT_CLOUDFLARE_MODEL, PROVIDER_BASE_URLS } from "./provider-constants";
import { parseAgentModelIds } from "./model-ids";
import { parseAgentModelRates } from "./pricing";
import { getAgentKeysForUse, migrateLegacyKey } from "./api-keys";

export function resolveAgentBaseUrl(preset: AgentProviderPreset, customUrl: string) {
	if (preset !== "custom") return PROVIDER_BASE_URLS[preset];
	const url = new URL(customUrl.trim());
	if (url.protocol !== "https:" || url.username || url.password || url.search || url.hash) throw new Error("Custom provider URL must be an HTTPS base URL without credentials or query parameters");
	return url.toString().replace(/\/$/, "");
}

export async function getAgentEnabled(env: CloudflareEnv): Promise<boolean> {
	const [saved] = await getDb(env).select({ enabled: appSettings.agentEnabled }).from(appSettings).where(eq(appSettings.id, AGENT_SETTINGS_ID)).limit(1);
	return saved?.enabled ?? true;
}

export async function getAgentProviderConfig(env: CloudflareEnv): Promise<AgentProviderConfig> {
	const [saved] = await getDb(env).select({ provider: appSettings.agentProvider, preset: appSettings.agentPreset, baseUrl: appSettings.agentBaseUrl, apiKey: appSettings.agentApiKey, model: appSettings.agentModel, rates: appSettings.agentModelRates }).from(appSettings).where(eq(appSettings.id, AGENT_SETTINGS_ID)).limit(1);
	const rates = parseAgentModelRates(saved?.rates ?? null);
	// A key left in the old plain-text column moves into the encrypted list, whichever provider is chosen now.
	if (saved?.apiKey && saved.provider !== "compatible") {
		// A failed move must not stop the assistant; it is tried again on the next request.
		try { await migrateLegacyKey(env, saved.preset && saved.preset !== "custom" ? PROVIDER_BASE_URLS[saved.preset] : saved.baseUrl || ""); }
		catch (error) { console.error("agent key migration", error instanceof Error ? error.name : "failed"); }
	}
	if (saved?.provider === "cloudflare") {
		const models = parseAgentModelIds(saved.model || env.AI_MODEL || DEFAULT_CLOUDFLARE_MODEL);
		return { provider: "cloudflare", preset: "openai", baseUrl: "", apiKey: "", apiKeys: [], model: models[0] || DEFAULT_CLOUDFLARE_MODEL, models, rates, source: "saved" };
	}
	if (saved?.provider === "compatible") {
		const preset = saved.preset || "custom";
		const baseUrl = resolveAgentBaseUrl(preset, saved.baseUrl || "");
		const models = parseAgentModelIds(saved.model || "");
		// Saved keys in failover order; before the key table exists, the old single key. An AI_API_KEY
		// for this endpoint is the last resort and is never recorded.
		const savedKeys = await getAgentKeysForUse(env, baseUrl);
		const environmentKey = env.AI_BASE_URL === baseUrl && env.AI_API_KEY ? [{ id: null, secret: env.AI_API_KEY }] : [];
		const apiKeys = [...(savedKeys ?? (saved.apiKey ? [{ id: null, secret: saved.apiKey }] : [])), ...environmentKey];
		return { provider: "compatible", preset, baseUrl, apiKey: apiKeys[0]?.secret ?? "", apiKeys, model: models[0] || "", models, rates, source: "saved" };
	}
	if (env.AI) { const model = env.AI_MODEL || DEFAULT_CLOUDFLARE_MODEL; return { provider: "cloudflare", preset: "openai", baseUrl: "", apiKey: "", apiKeys: [], model, models: [model], rates, source: "environment" }; }
	if (env.AI_BASE_URL && env.AI_API_KEY) { const model = env.AI_MODEL || "gpt-4o-mini"; return { provider: "compatible", preset: "custom", baseUrl: env.AI_BASE_URL, apiKey: env.AI_API_KEY, apiKeys: [{ id: null, secret: env.AI_API_KEY }], model, models: [model], rates, source: "environment" }; }
	return { provider: "cloudflare", preset: "openai", baseUrl: "", apiKey: "", apiKeys: [], model: DEFAULT_CLOUDFLARE_MODEL, models: [DEFAULT_CLOUDFLARE_MODEL], rates, source: "default" };
}

export async function getAgentProviderPublicConfig(env: CloudflareEnv): Promise<AgentProviderPublicConfig> {
	const { apiKey, apiKeys, ...config } = await getAgentProviderConfig(env);
	return { ...config, hasApiKey: !!apiKey, keyCount: apiKeys.length, configured: config.provider === "cloudflare" ? !!env.AI && config.models.length > 0 : !!apiKey && !!config.baseUrl && config.models.length > 0 };
}
