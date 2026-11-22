import { authorizeNativeDrive } from "@/lib/drive/auth";
import { createFolder, listItems } from "@/lib/drive/handlers";

export async function GET(request: Request) {
	const auth = await authorizeNativeDrive(request);
	if (auth.error) return auth.error;
	return listItems(auth, request);
}

export async function POST(request: Request) {
	const auth = await authorizeNativeDrive(request);
	if (auth.error) return auth.error;
	return createFolder(auth, request);
}
