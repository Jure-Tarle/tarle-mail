import * as React from "react";
import { cn } from "@/lib/utils";
import type { CheckboxProps } from "./checkbox-types";

export const Checkbox = React.forwardRef<HTMLInputElement, CheckboxProps>(
	({ className, ...props }, ref) => (
		<input
			type="checkbox"
			className={cn(
				"h-4 w-4 shrink-0 rounded border-neutral-300 text-blue-600 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-blue-600 focus-visible:ring-offset-2 disabled:cursor-not-allowed disabled:opacity-50",
				className,
			)}
			ref={ref}
			{...props}
		/>
	),
);
Checkbox.displayName = "Checkbox";

/**
 * A list-row checkbox with a 40 px round hit area around the 16 px box, so a click that lands next to
 * it still toggles it instead of opening the row behind. The negative margin keeps the layout unchanged.
 */
export const ListCheckbox = React.forwardRef<HTMLInputElement, CheckboxProps & { wrapperClassName?: string }>(
	({ wrapperClassName, className, ...props }, ref) => (
		<label
			className={cn(
				"relative z-10 -m-3 flex shrink-0 cursor-pointer items-center justify-self-start justify-center rounded-full p-3 transition-colors hover:bg-neutral-200/70 has-[:disabled]:cursor-not-allowed has-[:disabled]:hover:bg-transparent",
				wrapperClassName,
			)}
		>
			<Checkbox ref={ref} className={cn("cursor-pointer disabled:cursor-not-allowed", className)} {...props} />
		</label>
	),
);
ListCheckbox.displayName = "ListCheckbox";
