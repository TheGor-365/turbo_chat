# frozen_string_literal: true

# Durable owner review candidate. This is not a message, notification,
# delivery receipt, Send authorization or provider retry handle.
class CreateAiDialogueLiveOwnerProposals < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_dialogue_live_owner_proposals do |t|
      t.references :room, null: false, foreign_key: { on_delete: :cascade }
      t.references :owner, null: false, foreign_key: { to_table: :users, on_delete: :cascade }
      t.references :ai_dialogue_simulation, null: false, index: false,
        foreign_key: { on_delete: :cascade }
      t.references :ai_usage_reservation, null: false, index: false,
        foreign_key: { on_delete: :restrict }
      # Keep historical identity after an owner deletes or replaces the FAQ.
      t.bigint :ai_knowledge_asset_id, null: false
      # Source deletion must stale, not erase, an already recorded proposal.
      t.bigint :source_message_id, null: false
      t.references :ai_dialogue_policy_revision, null: false, index: false,
        foreign_key: { on_delete: :cascade }
      t.integer :policy_revision, null: false
      t.integer :knowledge_asset_revision, null: false
      t.string :request_hmac, null: false, limit: 64
      t.string :response_hmac, null: false, limit: 64
      t.string :faq_hmac, null: false, limit: 64
      t.text :candidate_body, null: false
      t.string :status, null: false, default: "pending", limit: 16
      t.datetime :reviewed_at
      t.timestamps
      t.index :ai_dialogue_simulation_id, unique: true, name: "idx_live_owner_proposal_run"
      t.index [:owner_id, :status, :created_at], name: "idx_live_owner_proposal_inbox"
      t.index :ai_usage_reservation_id, unique: true, name: "idx_live_owner_proposal_reservation"
      t.index :ai_knowledge_asset_id, name: "idx_live_owner_proposal_asset"
      t.index :source_message_id, name: "idx_live_owner_proposal_source"
      t.check_constraint "policy_revision > 0 AND knowledge_asset_revision >= 0",
        name: "live_owner_proposal_revisions"
      t.check_constraint "request_hmac ~ '^[0-9a-f]{64}$' AND response_hmac ~ '^[0-9a-f]{64}$' AND faq_hmac ~ '^[0-9a-f]{64}$'",
        name: "live_owner_proposal_hmacs"
      t.check_constraint "char_length(candidate_body) BETWEEN 1 AND 2400",
        name: "live_owner_proposal_candidate_size"
      t.check_constraint "status IN ('pending','accepted','rejected','stale')",
        name: "live_owner_proposal_status"
      t.check_constraint "(status = 'pending' AND reviewed_at IS NULL) OR (status <> 'pending' AND reviewed_at IS NOT NULL)",
        name: "live_owner_proposal_review_time"
    end
  end
end
