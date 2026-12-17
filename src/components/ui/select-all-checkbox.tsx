"use client";

import { useEffect, useRef } from "react";
import { Checkbox } from "./checkbox";

/**
 * A "Select all" row above a checkbox list: ticked when every item is selected, shown as a dash when only some
 * are, and a click selects all items or clears them.
 */
export function SelectAllCheckbox({ ids, selected, onChange, label, className = "" }: { ids: string[]; selected: string[]; onChange: (next: string[]) => void; label: string; className?: string }) {
	const ref = useRef<HTMLInputElement>(null);
	const count = ids.filter((id) => selected.includes(id)).length;
	const all = ids.length > 0 && count === ids.length;
	useEffect(() => {
		if (ref.current) ref.current.indeterminate = count > 0 && !all;
	}, [count, all]);
	return (
		<label className={`flex items-center gap-3 border-b border-neutral-200 pb-2 text-sm font-medium dark:border-neutral-800 ${className}`}>
			<Checkbox ref={ref} checked={all} onChange={() => onChange(all ? [] : ids)} />
			{label}
		</label>
	);
}
