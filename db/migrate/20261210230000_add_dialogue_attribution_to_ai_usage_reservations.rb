# frozen_string_literal: true

# One durable claim and reservation in the canonical ledger. The historical
# simulation ID is intentionally not a foreign key: deleting a policy/run
# must never delete or release an outstanding charge. No historical backfill.
class AddDialogueAttributionToAiUsageReservations < ActiveRecord::Migration[8.1]
  def change
    add_column :ai_usage_reservations, :dialogue_simulation_id, :bigint
    add_index :ai_usage_reservations, :dialogue_simulation_id, unique: true,
      where: "dialogue_simulation_id IS NOT NULL", name: "idx_usage_dialogue_simulation"
    add_check_constraint :ai_usage_reservations,
      "dialogue_simulation_id IS NULL OR (dialogue_simulation_id > 0 AND purpose = 'reply_unattended' AND operation_fingerprint IS NOT NULL)",
      name: "usage_dialogue_attribution"
  end
end
