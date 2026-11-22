import type { DriveItemParams } from "@/app/api/drive/items/[id]/types";
import { authorizeNativeDrive } from "@/lib/drive/auth";
import { setLink } from "@/lib/drive/handlers";

export async function POST(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeNativeDrive(request);
	if (auth.error) return auth.error;
	return setLink(auth, id, request);
}
