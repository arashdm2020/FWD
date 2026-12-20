\set ON_ERROR_STOP on
-- Run once, after the fresh production manifest has created the restricted roles.
BEGIN;
REVOKE CONNECT ON DATABASE fwd_production FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
\getenv consumer_password FWD_ROLE_CONSUMER_PASSWORD
CREATE ROLE fwd_login_consumer LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'consumer_password';
GRANT fwd_runtime TO fwd_login_consumer;
GRANT CONNECT ON DATABASE fwd_production TO fwd_login_consumer;
\getenv identity_password FWD_ROLE_IDENTITY_PASSWORD
CREATE ROLE fwd_login_identity LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'identity_password';
GRANT fwd_identity_runtime TO fwd_login_identity;
GRANT CONNECT ON DATABASE fwd_production TO fwd_login_identity;
\getenv passkey_password FWD_ROLE_PASSKEY_PASSWORD
CREATE ROLE fwd_login_passkey LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'passkey_password';
GRANT fwd_passkey_service TO fwd_login_passkey;
GRANT CONNECT ON DATABASE fwd_production TO fwd_login_passkey;
\getenv merchant_password FWD_ROLE_MERCHANT_PASSWORD
CREATE ROLE fwd_login_merchant LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'merchant_password';
GRANT fwd_merchant_management_runtime TO fwd_login_merchant;
GRANT CONNECT ON DATABASE fwd_production TO fwd_login_merchant;
\getenv treasury_password FWD_ROLE_TREASURY_PASSWORD
CREATE ROLE fwd_login_treasury LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'treasury_password';
GRANT fwd_treasury_review_runtime TO fwd_login_treasury;
GRANT CONNECT ON DATABASE fwd_production TO fwd_login_treasury;
\getenv voucher_password FWD_ROLE_VOUCHER_PASSWORD
CREATE ROLE fwd_login_voucher LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'voucher_password';
GRANT fwd_voucher_review_runtime TO fwd_login_voucher;
GRANT CONNECT ON DATABASE fwd_production TO fwd_login_voucher;
\getenv voucher_worker_password FWD_ROLE_VOUCHER_WORKER_PASSWORD
CREATE ROLE fwd_login_voucher_worker LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'voucher_worker_password';
GRANT fwd_voucher_expiry_worker TO fwd_login_voucher_worker;
GRANT CONNECT ON DATABASE fwd_production TO fwd_login_voucher_worker;
\getenv payout_worker_password FWD_ROLE_PAYOUT_WORKER_PASSWORD
CREATE ROLE fwd_login_payout_worker LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'payout_worker_password';
GRANT fwd_payout_expiry_runtime TO fwd_login_payout_worker;
GRANT CONNECT ON DATABASE fwd_production TO fwd_login_payout_worker;
\getenv telegram_worker_password FWD_ROLE_TELEGRAM_WORKER_PASSWORD
CREATE ROLE fwd_login_telegram_worker LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'telegram_worker_password';
GRANT fwd_telegram_delivery_worker TO fwd_login_telegram_worker;
GRANT CONNECT ON DATABASE fwd_production TO fwd_login_telegram_worker;
\getenv webhook_worker_password FWD_ROLE_WEBHOOK_WORKER_PASSWORD
CREATE ROLE fwd_login_webhook_worker LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD :'webhook_worker_password';
GRANT fwd_merchant_delivery_worker TO fwd_login_webhook_worker;
GRANT CONNECT ON DATABASE fwd_production TO fwd_login_webhook_worker;
COMMIT;
