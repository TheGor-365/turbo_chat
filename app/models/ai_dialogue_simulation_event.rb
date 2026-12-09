# frozen_string_literal: true

class AiDialogueSimulationEvent < ApplicationRecord
  belongs_to :ai_dialogue_simulation

  validates :sequence, numericality: { only_integer: true, greater_than: 0 }
  validates :event, :state, presence: true

  def readonly?
    persisted? || super
  end
end
