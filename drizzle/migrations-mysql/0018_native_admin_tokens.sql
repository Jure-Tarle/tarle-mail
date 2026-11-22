CREATE TABLE `native_admin_tokens` (
	`id` varchar(191) NOT NULL,
	`token_hash` varchar(191) NOT NULL,
	`user_id` varchar(191) NOT NULL,
	`api_key_id` varchar(191) NOT NULL,
	`scopes` longtext NOT NULL,
	`security_version` bigint NOT NULL,
	`created_at` bigint NOT NULL,
	`expires_at` bigint NOT NULL,
	`revoked_at` bigint,
	CONSTRAINT `native_admin_tokens_id` PRIMARY KEY(`id`),
	CONSTRAINT `native_admin_tokens_token_hash_unique` UNIQUE(`token_hash`)
);
--> statement-breakpoint
CREATE INDEX `native_admin_tokens_user_idx` ON `native_admin_tokens` (`user_id`);--> statement-breakpoint
CREATE INDEX `native_admin_tokens_api_key_idx` ON `native_admin_tokens` (`api_key_id`);--> statement-breakpoint
ALTER TABLE `native_admin_tokens` ADD CONSTRAINT `native_admin_tokens_user_id_users_id_fk` FOREIGN KEY (`user_id`) REFERENCES `users`(`id`) ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE `native_admin_tokens` ADD CONSTRAINT `native_admin_tokens_api_key_id_api_keys_id_fk` FOREIGN KEY (`api_key_id`) REFERENCES `api_keys`(`id`) ON DELETE cascade ON UPDATE no action;
