# frozen_string_literal: true

# No backfill, queue, provider, message or ledger mutation. A simulation
# journal must never be interpreted as delivery evidence.
class CreateAiDialogueSimulations < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_dialogue_simulations do |t|
      t.references :ai_dialogue_policy_revision, null: false, index: false,
        foreign_key: { on_delete: :cascade }
      # Historical IDs, not live association authority. Deletion invalidates
      # further progress through the canonical eligibility check.
      t.bigint :source_message_id, null: false
      t.bigint :consent_event_id, null: false
      t.integer :machine_version, null: false
      t.string :script_sha256, limit: 64, null: false
      t.timestamps
      t.index [:ai_dialogue_policy_revision_id, :source_message_id],
        unique: true, name: "idx_dialogue_simulation_source"
      t.check_constraint "source_message_id > 0 AND consent_event_id > 0 AND machine_version > 0 AND script_sha256 ~ '^[0-9a-f]{64}$'",
        name: "dialogue_simulation_identity"
    end

    create_table :ai_dialogue_simulation_events do |t|
      t.references :ai_dialogue_simulation, null: false, index: false,
        foreign_key: { on_delete: :cascade }
      t.integer :sequence, null: false
      t.string :event, null: false, limit: 32
      t.string :state, null: false, limit: 32
      t.string :reason, limit: 32
      t.timestamps
      t.index [:ai_dialogue_simulation_id, :sequence], unique: true,
        name: "idx_dialogue_simulation_sequence"
      t.check_constraint "sequence BETWEEN 1 AND 8", name: "dialogue_simulation_sequence"
      t.check_constraint "state IN ('eligible','queue_planned','context_planned','policy_checked','awaiting_approval','generation_planned','validation_pending','validated','simulation_completed','paused','escalated','failed')",
        name: "dialogue_simulation_state"
      t.check_constraint "(state IN ('paused','escalated','failed') AND reason IS NOT NULL) OR (state NOT IN ('paused','escalated','failed') AND reason IS NULL)",
        name: "dialogue_simulation_stop_reason"
    end
  end
end
