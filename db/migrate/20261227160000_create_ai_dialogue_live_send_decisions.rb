# frozen_string_literal: true

# Separate append-only owner decision for one exact settled FAQ delivery.
# Neither an accepted proposal nor its preparation HMAC is a Send grant.
class CreateAiDialogueLiveSendDecisions < ActiveRecord::Migration[8.1]
  def up
    create_table :ai_dialogue_live_send_decisions do |t|
      t.references :ai_dialogue_live_owner_proposal, null: false, index: false,
        foreign_key: { on_delete: :cascade }
      t.boolean :granted, null: false
      t.bigint :previous_decision_id
      t.string :delivery_hmac, null: false, limit: 64
      t.string :decision_hmac, null: false, limit: 64
      t.datetime :decided_at, null: false
      t.index [:ai_dialogue_live_owner_proposal_id, :granted], unique: true,
        name: "idx_live_send_decision_kind"
      t.check_constraint "(granted AND previous_decision_id IS NULL) OR (NOT granted AND previous_decision_id > 0 AND previous_decision_id IS NOT NULL)",
        name: "live_send_decision_predecessor"
      t.check_constraint "delivery_hmac ~ '^[0-9a-f]{64}$' AND decision_hmac ~ '^[0-9a-f]{64}$'",
        name: "live_send_decision_hmacs"
    end
  end

  def down
    return unless connection.table_exists?(:ai_dialogue_live_send_decisions)
    if connection.select_value("SELECT COUNT(*) FROM ai_dialogue_live_send_decisions").to_i.positive?
      raise ActiveRecord::IrreversibleMigration, "Live Send decisions exist; preserve them before rolling back."
    end
    drop_table :ai_dialogue_live_send_decisions
  end
end
