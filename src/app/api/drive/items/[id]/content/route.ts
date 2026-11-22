import { authorizeDrive } from "@/lib/drive/auth";
import { getItemContent } from "@/lib/drive/handlers";
import type { DriveItemParams } from "../types";

export async function GET(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeDrive(request);
	if (auth.error) return auth.error;
	return getItemContent(auth, id, request);
}
