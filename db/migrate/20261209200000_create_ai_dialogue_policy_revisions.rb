# frozen_string_literal: true

# Additive, no backfill and no activation of existing rooms.
class CreateAiDialoguePolicyRevisions < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_dialogue_policy_revisions do |t|
      t.references :room, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.integer :revision, null: false
      t.string :mode, null: false, limit: 16
      t.bigint :actor_membership_id
      t.bigint :peer_membership_id
      t.bigint :peer_id
      t.datetime :enabled_at
      t.bigint :max_spend_ticks
      t.integer :max_turns
      t.integer :max_duration_seconds
      t.integer :goal_revision
      t.integer :personal_revision
      t.string :context_fingerprint, limit: 64
      t.timestamps
      t.index [:room_id, :user_id, :revision], unique: true, name: "idx_dialogue_policy_revision"
      t.check_constraint "revision > 0 AND mode IN ('off', 'suggest', 'auto_limited', 'autonomous')",
        name: "dialogue_policy_mode_revision"
      t.check_constraint "mode = 'off' OR (actor_membership_id IS NOT NULL AND peer_membership_id IS NOT NULL AND peer_id IS NOT NULL AND peer_id <> user_id AND enabled_at IS NOT NULL AND max_spend_ticks IS NOT NULL AND max_spend_ticks > 0 AND max_turns IS NOT NULL AND max_turns > 0 AND max_duration_seconds IS NOT NULL AND max_duration_seconds > 0 AND goal_revision IS NOT NULL AND goal_revision > 0 AND personal_revision IS NOT NULL AND personal_revision >= 0 AND context_fingerprint IS NOT NULL)",
        name: "dialogue_policy_active_bounds"
    end

    create_table :ai_dialogue_consent_events do |t|
      t.references :ai_dialogue_policy_revision, null: false, index: false,
        foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.bigint :membership_id, null: false
      t.boolean :granted, null: false
      t.timestamps
      t.index [:ai_dialogue_policy_revision_id, :id], name: "idx_dialogue_consent_history"
    end
  end
end
