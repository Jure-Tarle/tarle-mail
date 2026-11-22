import { authorizeDrive } from "@/lib/drive/auth";
import { getAttachmentDriveStatus, saveAttachmentToDrive } from "@/lib/drive/save-attachment";
import type { SaveToDriveRouteParams } from "./types";

export async function GET(request: Request, { params }: SaveToDriveRouteParams) {
	const auth = await authorizeDrive(request, false);
	if (auth.error) return auth.error;
	const { attachmentId, messageId } = await params;
	return getAttachmentDriveStatus(auth, messageId, attachmentId);
}

/** Adds an attachment to the user's own Drive; the logic lives in `saveAttachmentToDrive`. */
export async function POST(request: Request, { params }: SaveToDriveRouteParams) {
	const auth = await authorizeDrive(request, true);
	if (auth.error) return auth.error;
	const { attachmentId, messageId } = await params;
	return saveAttachmentToDrive(auth, messageId, attachmentId);
}
