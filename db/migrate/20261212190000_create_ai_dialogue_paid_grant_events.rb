# frozen_string_literal: true

# No backfill and no live grant origin until verified account admission exists.
class CreateAiDialoguePaidGrantEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_dialogue_paid_grant_events do |t|
      t.references :ai_dialogue_policy_revision, null: false, index: false,
        foreign_key: {on_delete: :cascade}
      t.bigint :activation_event_id, null: false
      t.bigint :previous_event_id
      t.string :origin, null: false
      t.boolean :granted, null: false
      t.string :provider_model, null: false
      t.string :purpose, null: false
      t.string :profile_fingerprint, limit: 64, null: false
      t.bigint :max_total_ticks, null: false
      t.bigint :max_request_ticks, null: false
      t.integer :max_turns, null: false
      t.datetime :expires_at, null: false
      t.timestamps
      t.index [:ai_dialogue_policy_revision_id, :id], name: "idx_dialogue_paid_grant_history"
      t.index :previous_event_id, unique: true, where: "previous_event_id IS NOT NULL",
        name: "idx_dialogue_paid_grant_successor"
      t.index :ai_dialogue_policy_revision_id, unique: true, where: "previous_event_id IS NULL",
        name: "idx_dialogue_paid_grant_root"
    end
    add_check_constraint :ai_dialogue_paid_grant_events,
      "origin = 'test_rehearsal' AND purpose = 'reply_unattended' AND provider_model = 'grok-4.3'",
      name: "dialogue_paid_grant_rehearsal_only"
    add_check_constraint :ai_dialogue_paid_grant_events,
      "activation_event_id > 0 AND (previous_event_id IS NULL OR previous_event_id > 0) AND (granted OR previous_event_id IS NOT NULL)",
      name: "dialogue_paid_grant_identity"
    add_check_constraint :ai_dialogue_paid_grant_events,
      "max_request_ticks > 0 AND max_total_ticks >= max_request_ticks AND max_turns > 0 AND profile_fingerprint ~ '^[0-9a-f]{64}$'",
      name: "dialogue_paid_grant_bounds"
  end
end
