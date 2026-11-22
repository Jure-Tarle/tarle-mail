import { authenticateNativeRequest } from "@/lib/api/native-auth";
import { getEnv } from "@/lib/cloudflare";
import { deleteTemplate, updateTemplate, type TemplateInput } from "@/lib/templates/service";

type RouteContext = { params: Promise<{ id: string }> };

/** Changes `title`, `html` and/or `text` of a template. The web app has no edit route. */
export async function PATCH(request: Request, { params }: RouteContext) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	const input = (await request.json().catch(() => null)) as Pick<TemplateInput, "title" | "html" | "text"> | null;
	return updateTemplate(env, auth.user.id, (await params).id, input, auth.mailboxIds);
}

export async function DELETE(request: Request, { params }: RouteContext) {
	const env = getEnv();
	const auth = await authenticateNativeRequest(env, request, "mail:extras");
	if (auth instanceof Response) return auth;
	return deleteTemplate(env, auth.user.id, (await params).id, auth.mailboxIds);
}
