import { authorizeDrive } from "@/lib/drive/auth";
import { deleteItem, updateItem } from "@/lib/drive/handlers";
import type { DriveItemParams } from "./types";

/** Rename, move to trash or restore. */
export async function PATCH(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeDrive(request, true);
	if (auth.error) return auth.error;
	return updateItem(auth, id, request);
}

/** Permanently deletes an item the owner has already moved to the trash. */
export async function DELETE(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeDrive(request, true);
	if (auth.error) return auth.error;
	return deleteItem(auth, id);
}
