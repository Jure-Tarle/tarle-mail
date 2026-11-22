import { getEnv } from "@/lib/cloudflare";
import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { proxyRemoteImage } from "@/lib/remote-images/proxy";

/** Scope `jmap`, not `settings`: every native client needs the proxy to show mail without revealing the user's IP. */
export async function GET(request: Request) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "jmap");
	if (auth instanceof Response) return auth;
	return proxyRemoteImage(auth.user.id, request);
}
