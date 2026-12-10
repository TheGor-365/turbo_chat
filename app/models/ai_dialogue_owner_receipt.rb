# frozen_string_literal: true

class AiDialogueOwnerReceipt < ApplicationRecord
  belongs_to :ai_dialogue_policy_revision, optional: true
  belongs_to :ai_dialogue_simulation_event, optional: true

  validate :exact_source
  attr_readonly :ai_dialogue_policy_revision_id, :ai_dialogue_simulation_event_id

  private

  def exact_source
    return if ai_dialogue_policy_revision_id.present? ^ ai_dialogue_simulation_event_id.present?
    errors.add(:base, "Exactly one dialogue source is required")
  end
end
