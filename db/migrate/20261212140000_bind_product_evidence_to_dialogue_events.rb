# frozen_string_literal: true

class BindProductEvidenceToDialogueEvents < ActiveRecord::Migration[8.1]
  def change
    # Historical offline and planning events remain NULL; never infer a
    # product result from a simulation transition or backfill authority.
    add_column :ai_dialogue_simulation_events, :product_evidence_fingerprint, :string, limit: 64
    constraint = <<~SQL.squish
      product_evidence_fingerprint IS NULL OR (
        product_evidence_fingerprint ~ '^[0-9a-f]{64}$' AND sequence = 5 AND
        ((event = 'plan_suggestion' AND state = 'awaiting_approval') OR
         (event = 'escalate' AND state = 'escalated'))
      )
    SQL
    add_check_constraint :ai_dialogue_simulation_events, constraint, name: "dialogue_product_result_evidence"
  end
end
