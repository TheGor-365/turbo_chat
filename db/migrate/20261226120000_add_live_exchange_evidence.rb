# frozen_string_literal: true

class AddLiveExchangeEvidence < ActiveRecord::Migration[8.1]
  def change
    add_column :ai_usage_reservations, :live_tls_peer_sha256, :string, limit: 64
    add_column :ai_usage_reservations, :live_tls_body_hmac, :string, limit: 64
    add_column :ai_usage_reservations, :live_tls_exchange_hmac, :string, limit: 64

    # Legacy observations have no exchange proof. Never backfill synthetic evidence.
    add_check_constraint :ai_usage_reservations, <<~SQL.squish, name: "usage_live_tls_evidence"
      (live_tls_peer_sha256 IS NULL AND live_tls_body_hmac IS NULL AND live_tls_exchange_hmac IS NULL)
      OR (live_response_origin IS NOT NULL AND live_response_origin = 'http_observed'
        AND live_provider_response_id_hmac IS NOT NULL
        AND live_tls_peer_sha256 IS NOT NULL AND live_tls_peer_sha256 ~ '^[0-9a-f]{64}$'
        AND live_tls_body_hmac IS NOT NULL AND live_tls_body_hmac ~ '^[0-9a-f]{64}$'
        AND live_tls_exchange_hmac IS NOT NULL AND live_tls_exchange_hmac ~ '^[0-9a-f]{64}$')
    SQL
    add_index :ai_usage_reservations, :live_provider_response_id_hmac,
      name: "idx_usage_unique_native_response", unique: true,
      where: "live_response_origin = 'http_observed' AND live_provider_response_id_hmac IS NOT NULL"
  end
end
