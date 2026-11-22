import { authorizeDrive } from "@/lib/drive/auth";
import { addShare, getShares, removeShare } from "@/lib/drive/handlers";
import type { DriveItemParams } from "../types";

export async function GET(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeDrive(request);
	if (auth.error) return auth.error;
	return getShares(auth, id);
}

export async function POST(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeDrive(request, true);
	if (auth.error) return auth.error;
	return addShare(auth, id, request);
}

export async function DELETE(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeDrive(request, true);
	if (auth.error) return auth.error;
	return removeShare(auth, id, request);
}
