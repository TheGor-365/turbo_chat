# frozen_string_literal: true

# Append-only synthetic transport trace; never provider or delivery evidence.
class CreateAiDialogueOwnerTransportEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_dialogue_owner_transport_events do |t|
      t.references :ai_dialogue_owner_receipt, null: false, index: false,
        foreign_key: { on_delete: :cascade }
      t.integer :sequence, null: false
      t.string :event, limit: 40, null: false
      t.timestamps
      t.index [:ai_dialogue_owner_receipt_id, :sequence], unique: true, name: "idx_owner_transport_sequence"
      t.check_constraint "sequence BETWEEN 1 AND 5", name: "owner_transport_sequence_bound"
      t.check_constraint "event IN ('simulate_dispatch','simulate_pre_dispatch_failure','explicit_retry','simulate_transport_acceptance','simulate_definitive_rejection','simulate_timeout','simulate_disconnect')",
        name: "owner_transport_event_allowed"
    end
  end
end
