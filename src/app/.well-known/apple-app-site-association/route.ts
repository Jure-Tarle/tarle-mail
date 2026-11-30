/**
 * Apple app site association: lets iOS and macOS offer the passwords and verification codes saved for this server in the
 * sign-in fields of the native Tarle Mail apps (`webcredentials`). The apps carry the matching
 * `webcredentials:<this host>` entitlement. Apple fetches this file without credentials, so it bypasses Cloudflare
 * Access (`src/lib/security/access-bypass.ts`).
 */
const ASSOCIATION = {
	webcredentials: { apps: ["5X435322LC.com.tarle.mail.ios", "5X435322LC.com.tarle.mail.mac"] },
};

export function GET() {
	return Response.json(ASSOCIATION, { headers: { "Cache-Control": "public, max-age=3600" } });
}
