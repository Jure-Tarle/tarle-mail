import { authorizeDrive } from "@/lib/drive/auth";
import { setLink } from "@/lib/drive/handlers";
import type { DriveItemParams } from "../types";

export async function POST(request: Request, { params }: DriveItemParams) {
	const { id } = await params;
	const auth = await authorizeDrive(request, true);
	if (auth.error) return auth.error;
	return setLink(auth, id, request);
}
