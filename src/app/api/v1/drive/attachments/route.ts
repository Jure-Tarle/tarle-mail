import { authorizeNativeDrive } from "@/lib/drive/auth";
import { changeAttachments } from "@/lib/drive/handlers";

export async function POST(request: Request) {
	const auth = await authorizeNativeDrive(request);
	if (auth.error) return auth.error;
	return changeAttachments(auth, request);
}
