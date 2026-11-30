-- Remote images load by default again; spam and suspicious messages still never load them on their own.
UPDATE `users` SET `remote_content_mode` = 'allow' WHERE `remote_content_mode` = 'ask';
