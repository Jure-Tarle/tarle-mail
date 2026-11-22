import { authorizeDrive } from "@/lib/drive/auth";
import { createFolder, listItems } from "@/lib/drive/handlers";

export async function GET(request: Request) {
	const auth = await authorizeDrive(request);
	if (auth.error) return auth.error;
	return listItems(auth, request);
}

/** Creates a folder. */
export async function POST(request: Request) {
	const auth = await authorizeDrive(request, true);
	if (auth.error) return auth.error;
	return createFolder(auth, request);
}
