import { authorizeDrive } from "@/lib/drive/auth";
import { getAttachmentContent } from "@/lib/drive/handlers";
import type { DriveItemParams } from "../../../items/[id]/types";

export async function GET(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeDrive(request);
	if (auth.error) return auth.error;
	return getAttachmentContent(auth, id, request);
}
