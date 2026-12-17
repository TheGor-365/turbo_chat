# frozen_string_literal: true

class BindProductEvidenceToUsageReservations < ActiveRecord::Migration[8.1]
  def up
    # NULL is the historical/manual/offline contract. Never backfill
    # product identity or reinterpret any synthetic reservation.
    add_column :ai_usage_reservations, :product_evidence_fingerprint, :string, limit: 64
    constraint = <<~SQL.squish
      product_evidence_fingerprint IS NULL OR (
        product_evidence_fingerprint ~ '^[0-9a-f]{64}$' AND
        dialogue_simulation_id IS NOT NULL AND dialogue_simulation_id > 0 AND
        purpose = 'reply_unattended' AND operation_fingerprint IS NOT NULL
      )
    SQL
    add_check_constraint :ai_usage_reservations, constraint, name: "usage_product_evidence_binding"
  end

  def down
    # Dropping a binding on a financial hold would silently turn a product
    # reservation into a historical one. Require explicit reconciliation.
    if select_value("SELECT EXISTS (SELECT 1 FROM ai_usage_reservations WHERE product_evidence_fingerprint IS NOT NULL)")
      raise ActiveRecord::IrreversibleMigration, "Product attempt bindings must be preserved"
    end
    remove_check_constraint :ai_usage_reservations, name: "usage_product_evidence_binding"
    remove_column :ai_usage_reservations, :product_evidence_fingerprint
  end
end
