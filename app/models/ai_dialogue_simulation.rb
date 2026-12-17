# frozen_string_literal: true

class AiDialogueSimulation < ApplicationRecord
  belongs_to :ai_dialogue_policy_revision
  has_many :ai_dialogue_simulation_events

  validates :source_message_id, :consent_event_id, :machine_version,
    numericality: { only_integer: true, greater_than: 0 }
  validates :script_sha256, format: { with: /\A[0-9a-f]{64}\z/ }

  def readonly?
    persisted? || super
  end
end
