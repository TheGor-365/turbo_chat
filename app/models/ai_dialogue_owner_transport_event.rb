# frozen_string_literal: true

class AiDialogueOwnerTransportEvent < ApplicationRecord
  belongs_to :ai_dialogue_owner_receipt

  def readonly?
    persisted? || super
  end
end
