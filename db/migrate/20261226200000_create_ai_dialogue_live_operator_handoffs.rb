# frozen_string_literal: true

# Durable operator handoff after a settled, verified live response.
# Stores only bounded reason and evidence identities/HMACs, never provider text.
class CreateAiDialogueLiveOperatorHandoffs < ActiveRecord::Migration[8.1]
  def up
    create_table :ai_dialogue_live_operator_handoffs do |t|
      t.references :room, null: false, foreign_key: { on_delete: :cascade }
      t.references :owner, null: false, foreign_key: { to_table: :users, on_delete: :cascade }
      t.references :ai_dialogue_simulation, null: false, index: false,
        foreign_key: { on_delete: :cascade }
      t.references :ai_usage_reservation, null: false, index: false,
        foreign_key: { on_delete: :restrict }
      # Preserve the source identity so deletion/editing can stale the handoff.
      t.bigint :source_message_id, null: false
      t.references :ai_dialogue_policy_revision, null: false, index: false,
        foreign_key: { on_delete: :cascade }
      t.integer :policy_revision, null: false
      t.string :reason, null: false, limit: 48
      t.string :request_hmac, null: false, limit: 64
      t.string :response_hmac, null: false, limit: 64
      t.string :status, null: false, default: "pending", limit: 16
      t.datetime :acknowledged_at
      t.timestamps
      t.index :ai_dialogue_simulation_id, unique: true, name: "idx_live_operator_handoff_run"
      t.index :ai_usage_reservation_id, unique: true, name: "idx_live_operator_handoff_reservation"
      t.index [:owner_id, :status, :created_at], name: "idx_live_operator_handoff_inbox"
      t.index :source_message_id, name: "idx_live_operator_handoff_source"
      t.check_constraint "policy_revision > 0", name: "live_operator_handoff_revision"
      t.check_constraint "request_hmac ~ '^[0-9a-f]{64}$' AND response_hmac ~ '^[0-9a-f]{64}$'",
        name: "live_operator_handoff_hmacs"
      t.check_constraint "reason IN ('human_takeover','payment_or_refund','unapproved_commitment','permission_changed','limit_exhausted','missing_required_fact','operator_requested','unverified_source_claim','approved_faq_required')",
        name: "live_operator_handoff_reason"
      t.check_constraint "status IN ('pending','acknowledged','stale')",
        name: "live_operator_handoff_status"
      t.check_constraint "(status = 'pending' AND acknowledged_at IS NULL) OR (status <> 'pending' AND acknowledged_at IS NOT NULL)",
        name: "live_operator_handoff_ack_time"
    end
  end

  def down
    return unless connection.table_exists?(:ai_dialogue_live_operator_handoffs)
    if connection.select_value("SELECT COUNT(*) FROM ai_dialogue_live_operator_handoffs").to_i.positive?
      raise ActiveRecord::IrreversibleMigration,
        "Live operator handoffs exist; preserve them before rolling back this migration."
    end
    connection.drop_table :ai_dialogue_live_operator_handoffs
  end
end
