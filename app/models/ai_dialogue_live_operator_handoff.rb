# frozen_string_literal: true

class AiDialogueLiveOperatorHandoff < ApplicationRecord
  belongs_to :room
  belongs_to :owner, class_name: "User"
  belongs_to :ai_dialogue_simulation
  belongs_to :ai_usage_reservation
  belongs_to :ai_dialogue_policy_revision

  STATUSES = %w[pending acknowledged stale].freeze
  REASONS = (AiWorkspace::DialogueStructuredOutput::RISK_PRIORITY +
    %w[operator_requested unverified_source_claim approved_faq_required missing_required_fact]).freeze
  SHA = /\A[0-9a-f]{64}\z/

  validates :reason, inclusion: { in: REASONS }
  validates :status, inclusion: { in: STATUSES }
  validates :policy_revision, numericality: { only_integer: true, greater_than: 0 }
  validates :request_hmac, :response_hmac, format: { with: SHA }
  validate :acknowledgement_timestamp_matches_status

  attr_readonly :room_id, :owner_id, :ai_dialogue_simulation_id, :ai_usage_reservation_id,
    :source_message_id, :ai_dialogue_policy_revision_id, :policy_revision,
    :reason, :request_hmac, :response_hmac

  private

  def acknowledgement_timestamp_matches_status
    errors.add(:acknowledged_at, "must match handoff status") unless
      (status == "pending" && acknowledged_at.nil?) ||
      (%w[acknowledged stale].include?(status) && acknowledged_at.present?)
  end
end
