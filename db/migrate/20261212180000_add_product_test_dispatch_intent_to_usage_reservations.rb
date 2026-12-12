# frozen_string_literal: true

class AddProductTestDispatchIntentToUsageReservations < ActiveRecord::Migration[8.1]
  def up
    # Separate TEST-only dispatch intent. No historical inference, no
    # provider acknowledgement, no new charge or second accounting table.
    add_column :ai_usage_reservations, :product_test_dispatch_intent_at, :datetime
    constraint = <<~SQL.squish
      product_test_dispatch_intent_at IS NULL OR (
        product_evidence_fingerprint IS NOT NULL AND
        state = 'uncertain' AND uncertain_at IS NOT NULL AND
        product_test_dispatch_intent_at = uncertain_at AND
        actual_ticks IS NULL AND settled_at IS NULL AND
        allocated_ticks = reserved_ticks AND
        product_test_dispatch_intent_at >= created_at
      )
    SQL
    add_check_constraint :ai_usage_reservations, constraint, name: "usage_product_test_dispatch_intent"
  end

  def down
    if select_value("SELECT EXISTS (SELECT 1 FROM ai_usage_reservations WHERE product_test_dispatch_intent_at IS NOT NULL)")
      raise ActiveRecord::IrreversibleMigration, "Product test dispatch intent must be preserved"
    end
    remove_check_constraint :ai_usage_reservations, name: "usage_product_test_dispatch_intent"
    remove_column :ai_usage_reservations, :product_test_dispatch_intent_at
  end
end
