import type { DriveItemParams } from "@/app/api/drive/items/[id]/types";
import { authorizeNativeDrive } from "@/lib/drive/auth";
import { abortUpload, completeUpload, uploadPart } from "@/lib/drive/handlers";

export async function PUT(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeNativeDrive(request);
	if (auth.error) return auth.error;
	return uploadPart(auth, id, request);
}

export async function POST(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeNativeDrive(request);
	if (auth.error) return auth.error;
	return completeUpload(auth, id);
}

export async function DELETE(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeNativeDrive(request);
	if (auth.error) return auth.error;
	return abortUpload(auth, id);
}
