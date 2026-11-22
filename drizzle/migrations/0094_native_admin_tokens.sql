CREATE TABLE `native_admin_tokens` (
	`id` text PRIMARY KEY NOT NULL,
	`token_hash` text NOT NULL,
	`user_id` text NOT NULL,
	`api_key_id` text NOT NULL,
	`scopes` text NOT NULL,
	`security_version` integer NOT NULL,
	`created_at` integer NOT NULL,
	`expires_at` integer NOT NULL,
	`revoked_at` integer,
	FOREIGN KEY (`user_id`) REFERENCES `users`(`id`) ON UPDATE no action ON DELETE cascade,
	FOREIGN KEY (`api_key_id`) REFERENCES `api_keys`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE UNIQUE INDEX `native_admin_tokens_token_hash_unique` ON `native_admin_tokens` (`token_hash`);--> statement-breakpoint
CREATE INDEX `native_admin_tokens_user_idx` ON `native_admin_tokens` (`user_id`);--> statement-breakpoint
CREATE INDEX `native_admin_tokens_api_key_idx` ON `native_admin_tokens` (`api_key_id`);
