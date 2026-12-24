# frozen_string_literal: true

# Owner decisions only. No backfill, network, holds, or dispatch permission.
class AllowDialogueLivePilotPaidGrantEvents < ActiveRecord::Migration[8.1]
  TABLE = :ai_dialogue_paid_grant_events

  def up
    add_check_constraint TABLE,
      "purpose = 'reply_unattended' AND provider_model = 'grok-4.3' AND origin IN ('test_rehearsal', 'live_pilot')",
      name: "dialogue_paid_grant_origin"
    remove_check_constraint TABLE, name: "dialogue_paid_grant_rehearsal_only"
  end

  def down
    if select_value("SELECT 1 FROM ai_dialogue_paid_grant_events WHERE origin = 'live_pilot' LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Preserve live pilot owner decisions; use a forward fix."
    end
    add_check_constraint TABLE,
      "origin = 'test_rehearsal' AND purpose = 'reply_unattended' AND provider_model = 'grok-4.3'",
      name: "dialogue_paid_grant_rehearsal_only"
    remove_check_constraint TABLE, name: "dialogue_paid_grant_origin"
  end
end
