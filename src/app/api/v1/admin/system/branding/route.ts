import { NextResponse } from "next/server";
import { authorizeAdminSystem } from "@/lib/admin-system/auth";
import { getBranding } from "@/lib/branding/service";

/** Same as `GET /api/branding`. Changing the branding stays web only. */
export async function GET(request: Request) {
	const access = await authorizeAdminSystem(request);
	if (access instanceof Response) return access;
	return NextResponse.json(await getBranding(access.env), { headers: { "Cache-Control": "no-store" } });
}
