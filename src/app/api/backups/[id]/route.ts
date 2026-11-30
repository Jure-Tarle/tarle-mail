import { NextResponse } from "next/server";
import { removeBackup } from "@/lib/admin-system/backups";
import { assertPrimaryAdmin } from "@/lib/auth/admin";
import { requireUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";

export async function DELETE(
	request: Request,
	{ params }: { params: Promise<{ id: string }> },
) {
	const env = getEnv();
	try {
		const user = await requireUser(env, request);
		assertPrimaryAdmin(user);
		const { id } = await params;
		return await removeBackup(env, id);
	} catch {
		return NextResponse.json({ error: "Forbidden" }, { status: 403 });
	}
}
