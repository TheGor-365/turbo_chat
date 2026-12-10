# frozen_string_literal: true

# Only offline source references and explicit owner acknowledgement.
# No delivery, historical backfill, payload or message read cursor.
class CreateAiDialogueOwnerReceipts < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_dialogue_owner_receipts do |t|
      t.references :ai_dialogue_policy_revision, index: false,
        foreign_key: { on_delete: :cascade }
      t.references :ai_dialogue_simulation_event, index: false,
        foreign_key: { on_delete: :cascade }
      t.datetime :acknowledged_at
      t.timestamps
      t.index :ai_dialogue_policy_revision_id, unique: true, name: "idx_dialogue_receipt_policy"
      t.index :ai_dialogue_simulation_event_id, unique: true, name: "idx_dialogue_receipt_event"
      t.check_constraint "(ai_dialogue_policy_revision_id IS NULL) <> (ai_dialogue_simulation_event_id IS NULL)",
        name: "dialogue_receipt_exact_source"
    end
  end
end
