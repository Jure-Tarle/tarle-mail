import type { DriveItemParams } from "@/app/api/drive/items/[id]/types";
import { authorizeNativeDrive } from "@/lib/drive/auth";
import { getAttachmentContent } from "@/lib/drive/handlers";

export async function GET(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeNativeDrive(request);
	if (auth.error) return auth.error;
	return getAttachmentContent(auth, id, request);
}
