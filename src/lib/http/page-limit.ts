/**
 * A `limit` query parameter as a whole number between 1 and `max`; anything else (missing, negative, not a number)
 * gives `fallback`. SQLite reads `LIMIT -1` as "no limit", so an unchecked value would return every row.
 */
export function pageLimit(value: string | null, fallback: number, max: number): number {
	const number = value === null || value.trim() === "" ? Number.NaN : Number(value);
	if (!Number.isFinite(number) || number < 1) return fallback;
	return Math.min(Math.floor(number), max);
}

/** An `offset` query parameter as a whole number of at least 0. */
export function pageOffset(value: string | null): number {
	const number = value === null ? 0 : Number(value);
	return Number.isFinite(number) && number > 0 ? Math.floor(number) : 0;
}
