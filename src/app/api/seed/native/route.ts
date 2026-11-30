import { NextResponse } from "next/server";
import { getEnv } from "@/lib/cloudflare";
import { resetNativeFixtures, seedNativeFixtures } from "@/lib/seed-native";

/** Dev-only fixtures for the native apps' tests. `?reset=1` removes what a previous run created first. */
export async function POST(request: Request) {
	if (process.env.NODE_ENV === "production") {
		return NextResponse.json({ error: "Not available in production" }, { status: 403 });
	}
	const env = getEnv();
	if (new URL(request.url).searchParams.get("reset") === "1") await resetNativeFixtures(env);
	return NextResponse.json({ ok: true, ...(await seedNativeFixtures(env)) });
}
