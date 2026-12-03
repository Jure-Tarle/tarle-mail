-- Remote images load by default again (as in Gmail and Apple Mail): they go through the image proxy,
-- and spam or suspicious messages still never load them on their own.
UPDATE `users` SET `remote_content_mode` = 'allow' WHERE `remote_content_mode` = 'ask';
