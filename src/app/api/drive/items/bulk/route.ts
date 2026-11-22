import { authorizeDrive } from "@/lib/drive/auth";
import { bulkItems } from "@/lib/drive/handlers";

export async function POST(request: Request) {
	const auth = await authorizeDrive(request, true);
	if (auth.error) return auth.error;
	return bulkItems(auth, request);
}
