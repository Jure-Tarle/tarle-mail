import { NextResponse } from "next/server";
import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { listDeviceKeys } from "@/lib/auth/device-keys";

/** The account's own signed-in devices, as in Settings > Devices on the web. */
export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	return NextResponse.json({ devices: await listDeviceKeys(env, auth.user.id) });
}
