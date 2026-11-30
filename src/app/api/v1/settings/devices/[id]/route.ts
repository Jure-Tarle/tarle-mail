import { NextResponse } from "next/server";
import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { revokeDeviceKey } from "@/lib/auth/device-keys";

/** Signs one of the account's own devices out. Another account's device id is a 404. */
export async function DELETE(request: Request, { params }: { params: Promise<{ id: string }> }) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "settings");
	if (auth instanceof Response) return auth;
	const { id } = await params;
	if (!(await revokeDeviceKey(env, auth.user.id, id))) return NextResponse.json({ error: "Device not found" }, { status: 404 });
	return NextResponse.json({ ok: true });
}
