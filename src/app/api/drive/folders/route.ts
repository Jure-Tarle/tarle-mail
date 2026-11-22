import { authorizeDrive } from "@/lib/drive/auth";
import { listFolders } from "@/lib/drive/handlers";

export async function GET(request: Request) {
	const auth = await authorizeDrive(request);
	if (auth.error) return auth.error;
	return listFolders(auth);
}
