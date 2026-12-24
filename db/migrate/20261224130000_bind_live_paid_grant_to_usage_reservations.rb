# frozen_string_literal: true

# Historical accounting attribution, no backfill and no provider permission.
class BindLivePaidGrantToUsageReservations < ActiveRecord::Migration[8.1]
  TABLE = :ai_usage_reservations

  def up
    add_column TABLE, :live_paid_grant_event_id, :bigint
    add_index TABLE, :live_paid_grant_event_id, where: "live_paid_grant_event_id IS NOT NULL",
      name: "idx_usage_live_paid_grant"
    add_check_constraint TABLE,
      "live_paid_grant_event_id IS NULL OR (live_paid_grant_event_id > 0 AND dialogue_simulation_id IS NOT NULL AND product_evidence_fingerprint IS NULL AND product_test_dispatch_intent_at IS NULL)",
      name: "usage_live_paid_grant_binding"
  end

  def down
    if select_value("SELECT 1 FROM ai_usage_reservations WHERE live_paid_grant_event_id IS NOT NULL LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Preserve attributed live accounting; use a forward fix."
    end
    remove_check_constraint TABLE, name: "usage_live_paid_grant_binding"
    remove_index TABLE, name: "idx_usage_live_paid_grant"
    remove_column TABLE, :live_paid_grant_event_id
  end
end
