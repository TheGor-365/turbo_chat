# frozen_string_literal: true

# Explicit peer decision for ONE policy revision, never a manual-context grant.
class AiDialogueConsentEvent < ApplicationRecord
  belongs_to :ai_dialogue_policy_revision
  belongs_to :user

  validates :granted, inclusion: { in: [true, false] }
  validates :membership_id, numericality: { only_integer: true, greater_than: 0 }

  def readonly?
    persisted? || super
  end
end
