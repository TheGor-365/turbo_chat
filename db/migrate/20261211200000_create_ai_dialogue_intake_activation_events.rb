# frozen_string_literal: true

# No backfill: historical product setup and consent never imply activation.
class CreateAiDialogueIntakeActivationEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_dialogue_intake_activation_events do |t|
      t.references :ai_dialogue_policy_revision, null: false, index: false,
        foreign_key: {on_delete: :cascade}
      t.bigint :consent_event_id, null: false
      t.boolean :enabled, null: false
      t.timestamps
      t.index [:ai_dialogue_policy_revision_id, :id], name: "idx_dialogue_intake_activation_history"
    end
    add_check_constraint :ai_dialogue_intake_activation_events,
      "consent_event_id > 0", name: "dialogue_intake_activation_consent"
  end
end
