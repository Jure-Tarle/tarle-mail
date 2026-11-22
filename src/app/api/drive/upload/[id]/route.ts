import { authorizeDrive } from "@/lib/drive/auth";
import { abortUpload, completeUpload, uploadPart } from "@/lib/drive/handlers";
import type { DriveItemParams } from "../../items/[id]/types";

/** Uploads one part. The body is the raw bytes of the part. */
export async function PUT(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeDrive(request, true);
	if (auth.error) return auth.error;
	return uploadPart(auth, id, request);
}

/** Finishes the upload from the recorded parts and makes the file visible. */
export async function POST(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeDrive(request, true);
	if (auth.error) return auth.error;
	return completeUpload(auth, id);
}

/** Abandons an upload and discards what was sent. */
export async function DELETE(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeDrive(request, true);
	if (auth.error) return auth.error;
	return abortUpload(auth, id);
}
