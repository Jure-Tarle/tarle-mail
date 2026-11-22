import { authorizeNativeDrive } from "@/lib/drive/auth";
import { listFolders } from "@/lib/drive/handlers";

export async function GET(request: Request) {
	const auth = await authorizeNativeDrive(request);
	if (auth.error) return auth.error;
	return listFolders(auth);
}
