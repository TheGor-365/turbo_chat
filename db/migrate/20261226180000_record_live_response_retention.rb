# frozen_string_literal: true

class RecordLiveResponseRetention < ActiveRecord::Migration[8.1]
  def up
    add_column :ai_usage_reservations, :live_response_retention, :string, limit: 8
    add_check_constraint :ai_usage_reservations, <<~SQL.squish, name: "usage_live_response_retention"
      live_response_retention IS NULL OR
      (live_tls_exchange_hmac IS NOT NULL AND live_response_origin IS NOT NULL
        AND live_response_origin = 'http_observed'
        AND live_response_retention IN ('enabled', 'disabled', 'missing', 'invalid'))
    SQL
  end

  def down
    if select_value("SELECT 1 FROM ai_usage_reservations WHERE live_response_retention IS NOT NULL LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Cannot discard signed response retention observations"
    end
    remove_check_constraint :ai_usage_reservations, name: "usage_live_response_retention"
    remove_column :ai_usage_reservations, :live_response_retention
  end
end
