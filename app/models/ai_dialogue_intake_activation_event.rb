# frozen_string_literal: true

# Owner's append-only intake decision for one exact product revision and
# peer consent event. It is never an authorization to call a model or send.
# The historical consent ID, like the journal's, is not a bearer credential.
class AiDialogueIntakeActivationEvent < ApplicationRecord
  belongs_to :ai_dialogue_policy_revision

  validates :consent_event_id, numericality: { only_integer: true, greater_than: 0 }
  validates :enabled, inclusion: { in: [true, false] }

  def readonly?
    persisted? || super
  end
end
