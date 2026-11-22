import { authorizeNativeDrive } from "@/lib/drive/auth";
import { startUpload } from "@/lib/drive/handlers";

export async function POST(request: Request) {
	const auth = await authorizeNativeDrive(request);
	if (auth.error) return auth.error;
	return startUpload(auth, request);
}
