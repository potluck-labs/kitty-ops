-- Runs once, when Postgres starts on an empty data volume.
--
-- The backend logs in as kitty_app. The first migration creates kitty_app with no password,
-- and only when the role is missing, so the local stack creates it first with a password.
-- This password is for the local stack only and is not a secret.
CREATE ROLE kitty_app LOGIN PASSWORD 'kitty_app_local';
