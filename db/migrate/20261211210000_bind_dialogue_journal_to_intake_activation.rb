# frozen_string_literal: true

# Reuse the existing journal; never backfill a historical synthetic row
# with product authority. Exact cross-row identity is revalidated by intake.
class BindDialogueJournalToIntakeActivation < ActiveRecord::Migration[8.1]
  def change
    add_column :ai_dialogue_simulations, :activation_event_id, :bigint
    add_check_constraint :ai_dialogue_simulations,
      "activation_event_id IS NULL OR (activation_event_id > 0 AND source_version IS NOT NULL)",
      name: "dialogue_simulation_activation_identity"
  end
end
