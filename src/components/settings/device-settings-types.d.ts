export type MobileDevice = {
	id: string;
	name: string;
	createdAt: string;
	lastUsedAt: string | null;
	scopes: string[];
	pushEnabled: boolean;
};
