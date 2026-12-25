# frozen_string_literal: true

# A separate production-intent identity. No historical backfill, provider
# call, automatic release or permission. Preserve ambiguous allocations.
class AddLivePilotDispatchIntentToUsageReservations < ActiveRecord::Migration[8.1]
  TABLE = :ai_usage_reservations
  CONSTRAINT = "usage_live_dispatch_intent"

  def up
    add_column TABLE, :live_dispatch_intent_at, :datetime
    add_column TABLE, :live_dispatch_request_hmac, :string, limit: 64
    add_column TABLE, :live_dispatch_evidence_fingerprint, :string, limit: 64
    add_check_constraint TABLE,
      "(live_dispatch_intent_at IS NULL AND live_dispatch_request_hmac IS NULL AND live_dispatch_evidence_fingerprint IS NULL) OR (live_dispatch_intent_at IS NOT NULL AND live_dispatch_request_hmac IS NOT NULL AND live_dispatch_evidence_fingerprint IS NOT NULL AND live_paid_grant_event_id IS NOT NULL AND live_dispatch_request_hmac ~ '^[0-9a-f]{64}$' AND live_dispatch_evidence_fingerprint ~ '^[0-9a-f]{64}$' AND state = 'uncertain' AND uncertain_at IS NOT NULL AND live_dispatch_intent_at = uncertain_at AND live_dispatch_intent_at >= created_at AND actual_ticks IS NULL AND settled_at IS NULL AND allocated_ticks = reserved_ticks)",
      name: CONSTRAINT
  end

  def down
    if select_value("SELECT 1 FROM ai_usage_reservations WHERE live_dispatch_intent_at IS NOT NULL LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Preserve live intent and uncertain accounting; use a forward fix."
    end
    remove_check_constraint TABLE, name: CONSTRAINT
    remove_column TABLE, :live_dispatch_evidence_fingerprint
    remove_column TABLE, :live_dispatch_request_hmac
    remove_column TABLE, :live_dispatch_intent_at
  end
end
