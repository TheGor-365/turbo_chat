-- Disposable CI-only read-only probe. Run in a fresh statement; never
-- terminate or disclose other sessions. A prepared transaction can outlive its client.
SELECT
  CASE WHEN current_database() = 'turbo_chat_pro'
    AND current_user = 'postgres'
    AND current_setting('server_version_num')::integer / 10000 = 18
    AND current_setting('transaction_read_only') = 'on'
    AND EXISTS (SELECT 1 FROM pg_roles WHERE rolname = current_user AND rolsuper)
    THEN 1 ELSE 0 END AS probe_ok,
  (SELECT count(*) FROM pg_stat_activity
    WHERE datname = current_database() AND pid <> pg_backend_pid()
      AND backend_type <> 'autovacuum worker') AS other_database_backends,
  (SELECT count(*) FROM pg_prepared_xacts WHERE database = current_database()) AS prepared_transactions;
