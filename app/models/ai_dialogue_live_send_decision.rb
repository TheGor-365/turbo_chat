# frozen_string_literal: true

# The proposal holds the historical owner, room and causal evidence.
# A decision is immutable, and a revocation is a distinct successor.
class AiDialogueLiveSendDecision < ApplicationRecord
  belongs_to :ai_dialogue_live_owner_proposal

  validates :granted, inclusion: { in: [true, false] }
  validates :delivery_hmac, :decision_hmac, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :decided_at, presence: true
  validate :predecessor_matches_kind

  def readonly?
    persisted? || super
  end

  private

  def predecessor_matches_kind
    return if granted == true && previous_decision_id.nil?
    return if granted == false && previous_decision_id.is_a?(Integer) && previous_decision_id.positive?
    errors.add(:previous_decision_id, :invalid)
  end
end
