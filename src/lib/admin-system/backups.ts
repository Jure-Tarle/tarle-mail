import { NextResponse } from "next/server";
import { getBackupConfigurationStatus } from "@/lib/backups/export";
import { runDatabaseBackup } from "@/lib/backups/runner";
import { createBackupRecord, deleteBackup, getBackupSettings, listBackups } from "@/lib/backups/service";

/** Backup list, create and delete behind `/api/backups` and `/api/v1/admin/system/backups`. Restore and download stay web only. */
export async function getBackups(env: CloudflareEnv) {
	const [settings, backupList] = await Promise.all([getBackupSettings(env), listBackups(env)]);
	return NextResponse.json({ settings, backups: backupList, configuration: getBackupConfigurationStatus(env) });
}

export async function createBackup(env: CloudflareEnv, userId: string) {
	try {
		const backupId = await createBackupRecord(env, "manual", userId);
		await runDatabaseBackup(env, backupId);
		return NextResponse.json({ backupId });
	} catch (error) {
		const message = error instanceof Error ? error.message : "Failed to run backup";
		return NextResponse.json({ error: message }, { status: 400 });
	}
}

export async function removeBackup(env: CloudflareEnv, id: string) {
	try {
		if (!(await deleteBackup(env, id))) return NextResponse.json({ error: "Backup not found" }, { status: 404 });
		return NextResponse.json({ ok: true });
	} catch (error) {
		return NextResponse.json({ error: error instanceof Error ? error.message : "Could not delete the backup" }, { status: 409 });
	}
}
