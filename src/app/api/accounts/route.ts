import { createAccount, listAccounts, removeAccounts } from "@/lib/admin/accounts";
import { requireTeamAdmin } from "./utils";

export async function GET(request: Request) {
	const access = await requireTeamAdmin(request);
	if (access.error) return access.error;
	return listAccounts(access.env);
}

export async function POST(request: Request) {
	const access = await requireTeamAdmin(request);
	if (access.error) return access.error;
	return createAccount(access.env, access.user!, request);
}

export async function DELETE(request: Request) {
	const access = await requireTeamAdmin(request);
	if (access.error) return access.error;
	return removeAccounts(access.env, access.user!, request);
}
