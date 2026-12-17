import { getClientIp } from "./client-ip";

/**
 * Key rate limits by the resolved client IP. Without a per-client key every
 * visitor lands in one shared "unknown" bucket and scanners can lock out
 * legitimate logins; trusting raw forwarding headers here would be worse —
 * a client could rotate them to leave the bucket entirely.
 */
function clientRateLimitKey(request: Request): string {
	return getClientIp(request) ?? "unknown";
}

/** Mobile sign-ins have their own, stricter budget (they skip Turnstile). */
export async function allowDeviceLoginAttempt(env: CloudflareEnv, request: Request): Promise<boolean> {
	const limiter = env.DEVICE_LOGIN_RATE_LIMIT ?? env.LOGIN_RATE_LIMIT;
	if (!limiter) return true;
	try {
		return (await limiter.limit({ key: `device:${clientRateLimitKey(request)}` })).success;
	} catch (error) {
		console.warn("Device login rate limiter unavailable", error);
		return true;
	}
}

/**
 * The same budget per account, whatever the client's address: the app sign-in is public, and a botnet would
 * otherwise get the per-IP budget once per address. Fails closed, because it is the only bound on guessing.
 */
export async function allowDeviceAccountAttempt(env: CloudflareEnv, account: string): Promise<boolean> {
	const limiter = env.DEVICE_LOGIN_RATE_LIMIT ?? env.LOGIN_RATE_LIMIT;
	if (!limiter) return true;
	try {
		return (await limiter.limit({ key: `device-account:${account.toLowerCase()}` })).success;
	} catch (error) {
		console.warn("Device login rate limiter unavailable", error);
		return false;
	}
}

/**
 * Public booking submissions send mail from the host's address, so they get a per-client budget of their own.
 * Fails closed: without a working limiter the public form would be an unthrottled mail relay.
 */
export async function allowBookingAttempt(env: CloudflareEnv, request: Request): Promise<boolean> {
	return allowPublicWrite(env, request, "booking");
}

/** Slot lookups on a public booking page; a page view makes one, so the login budget (20 a minute) is ample. */
export async function allowBookingLookup(env: CloudflareEnv, request: Request): Promise<boolean> {
	return allowPublicWrite(env, request, "booking-view");
}

/** Anonymous OAuth client registrations write a row each; the login budget (20 a minute) is plenty for real clients. */
export async function allowOAuthRegistration(env: CloudflareEnv, request: Request): Promise<boolean> {
	return allowPublicWrite(env, request, "oauth-register");
}

async function allowPublicWrite(env: CloudflareEnv, request: Request, bucket: string): Promise<boolean> {
	if (!env.LOGIN_RATE_LIMIT) return true;
	try {
		return (await env.LOGIN_RATE_LIMIT.limit({ key: `${bucket}:${clientRateLimitKey(request)}` })).success;
	} catch (error) {
		console.warn(`${bucket} rate limiter unavailable`, error);
		return false;
	}
}

export async function allowLoginAttempt(env: CloudflareEnv, request: Request): Promise<boolean> {
	if (!env.LOGIN_RATE_LIMIT) return true;
	try {
		const outcome = await env.LOGIN_RATE_LIMIT.limit({ key: clientRateLimitKey(request) });
		return outcome.success;
	} catch (error) {
		console.warn("Login rate limiter unavailable", error);
		return true;
	}
}
