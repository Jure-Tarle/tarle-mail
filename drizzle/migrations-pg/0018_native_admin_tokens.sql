CREATE TABLE "native_admin_tokens" (
	"id" text PRIMARY KEY NOT NULL,
	"token_hash" text NOT NULL,
	"user_id" text NOT NULL,
	"api_key_id" text NOT NULL,
	"scopes" text NOT NULL,
	"security_version" bigint NOT NULL,
	"created_at" bigint NOT NULL,
	"expires_at" bigint NOT NULL,
	"revoked_at" bigint,
	CONSTRAINT "native_admin_tokens_token_hash_unique" UNIQUE("token_hash")
);
--> statement-breakpoint
CREATE INDEX "native_admin_tokens_user_idx" ON "native_admin_tokens" USING btree ("user_id");--> statement-breakpoint
CREATE INDEX "native_admin_tokens_api_key_idx" ON "native_admin_tokens" USING btree ("api_key_id");--> statement-breakpoint
ALTER TABLE "native_admin_tokens" ADD CONSTRAINT "native_admin_tokens_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "native_admin_tokens" ADD CONSTRAINT "native_admin_tokens_api_key_id_api_keys_id_fk" FOREIGN KEY ("api_key_id") REFERENCES "public"."api_keys"("id") ON DELETE cascade ON UPDATE no action;
