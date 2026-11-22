import { requireUser } from "@/lib/auth/cookies";
import { getEnv } from "@/lib/cloudflare";
import { blockContactForMailbox } from "@/lib/contacts/handlers";

export async function POST(request: Request) {
	const env = getEnv();
	return blockContactForMailbox(env, await requireUser(env, request), request);
}
