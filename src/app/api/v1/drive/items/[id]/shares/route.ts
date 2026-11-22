import type { DriveItemParams } from "@/app/api/drive/items/[id]/types";
import { authorizeNativeDrive } from "@/lib/drive/auth";
import { addShare, getShares, removeShare } from "@/lib/drive/handlers";

export async function GET(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeNativeDrive(request);
	if (auth.error) return auth.error;
	return getShares(auth, id);
}

export async function POST(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeNativeDrive(request);
	if (auth.error) return auth.error;
	return addShare(auth, id, request);
}

export async function DELETE(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeNativeDrive(request);
	if (auth.error) return auth.error;
	return removeShare(auth, id, request);
}
