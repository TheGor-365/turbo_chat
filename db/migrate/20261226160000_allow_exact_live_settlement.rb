# frozen_string_literal: true

class AllowExactLiveSettlement < ActiveRecord::Migration[8.1]
  IDENTITY = <<~SQL.squish
    (live_dispatch_intent_at IS NULL AND live_dispatch_request_hmac IS NULL
      AND live_dispatch_evidence_fingerprint IS NULL)
    OR (live_dispatch_intent_at IS NOT NULL AND live_dispatch_request_hmac IS NOT NULL
      AND live_dispatch_evidence_fingerprint IS NOT NULL AND live_paid_grant_event_id IS NOT NULL
      AND live_dispatch_request_hmac ~ '^[0-9a-f]{64}$'
      AND live_dispatch_evidence_fingerprint ~ '^[0-9a-f]{64}$'
      AND uncertain_at IS NOT NULL AND live_dispatch_intent_at = uncertain_at
      AND live_dispatch_intent_at >= created_at AND (%s))
  SQL
  HOLD = <<~SQL.squish
    state = 'uncertain' AND actual_ticks IS NULL AND settled_at IS NULL AND allocated_ticks = reserved_ticks
  SQL
  EXACT = <<~SQL.squish
    state = 'settled' AND live_response_observed_at IS NOT NULL
      AND live_response_origin = 'http_observed' AND live_tls_exchange_hmac IS NOT NULL
      AND live_response_cost_ticks IS NOT NULL AND live_response_cost_ticks > 0
      AND actual_ticks IS NOT NULL AND actual_ticks = live_response_cost_ticks
      AND allocated_ticks = actual_ticks AND settled_at IS NOT NULL AND settled_at >= live_response_observed_at
  SQL

  def up
    replace_constraint("(#{HOLD}) OR (#{EXACT})")
  end

  def down
    if select_value("SELECT 1 FROM ai_usage_reservations WHERE live_dispatch_intent_at IS NOT NULL AND state = 'settled' LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Cannot discard settled live accounting"
    end
    replace_constraint(HOLD)
  end

  private

  def replace_constraint(condition)
    remove_check_constraint :ai_usage_reservations, name: "usage_live_dispatch_intent"
    add_check_constraint :ai_usage_reservations, format(IDENTITY, condition), name: "usage_live_dispatch_intent"
  end
end
