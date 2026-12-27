# frozen_string_literal: true

# Real committed output attribution, distinct from simulation completion.
# Historical message/decision IDs are not foreign keys: deleting a message
# must not erase the exact committed event or turn it into a retry handle.
class BindLiveReplyToDialogueJournal < ActiveRecord::Migration[8.1]
  TABLE = :ai_dialogue_simulation_events
  LEGACY_STATES = "'eligible','queue_planned','context_planned','policy_checked','awaiting_approval','generation_planned','validation_pending','validated','simulation_completed','paused','escalated','failed'"

  def up
    add_column TABLE, :live_send_decision_id, :bigint
    add_column TABLE, :live_reply_message_id, :bigint
    add_column TABLE, :live_reply_hmac, :string, limit: 64
    add_index TABLE, :live_send_decision_id, unique: true, where: "live_send_decision_id IS NOT NULL",
      name: "idx_dialogue_live_reply_decision"
    add_index TABLE, :live_reply_message_id, unique: true, where: "live_reply_message_id IS NOT NULL",
      name: "idx_dialogue_live_reply_message"
    remove_check_constraint TABLE, name: "dialogue_simulation_state"
    add_check_constraint TABLE, "state IN (#{LEGACY_STATES},'live_reply_committed')",
      name: "dialogue_simulation_state"
    add_check_constraint TABLE, <<~SQL.squish, name: "dialogue_live_reply_binding"
      (event = 'commit_live_reply' AND state = 'live_reply_committed' AND sequence = 6
        AND live_send_decision_id IS NOT NULL AND live_send_decision_id > 0
        AND live_reply_message_id IS NOT NULL AND live_reply_message_id > 0
        AND live_reply_hmac IS NOT NULL AND live_reply_hmac ~ '^[0-9a-f]{64}$')
      OR (event <> 'commit_live_reply' AND state <> 'live_reply_committed'
        AND live_send_decision_id IS NULL AND live_reply_message_id IS NULL AND live_reply_hmac IS NULL)
    SQL
  end

  def down
    if connection.select_value("SELECT COUNT(*) FROM ai_dialogue_simulation_events WHERE live_send_decision_id IS NOT NULL OR state = 'live_reply_committed'").to_i.positive?
      raise ActiveRecord::IrreversibleMigration, "Committed live replies exist; preserve attribution before rollback."
    end
    remove_check_constraint TABLE, name: "dialogue_live_reply_binding"
    remove_check_constraint TABLE, name: "dialogue_simulation_state"
    add_check_constraint TABLE, "state IN (#{LEGACY_STATES})", name: "dialogue_simulation_state"
    remove_index TABLE, name: "idx_dialogue_live_reply_decision"
    remove_index TABLE, name: "idx_dialogue_live_reply_message"
    remove_column TABLE, :live_reply_hmac
    remove_column TABLE, :live_reply_message_id
    remove_column TABLE, :live_send_decision_id
  end
end
