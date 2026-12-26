# frozen_string_literal: true

class AiDialogueLiveOwnerProposal < ApplicationRecord
  belongs_to :room
  belongs_to :owner, class_name: "User"
  belongs_to :ai_dialogue_simulation
  belongs_to :ai_usage_reservation
  belongs_to :ai_knowledge_asset
  belongs_to :source_message, class_name: "Message"
  belongs_to :ai_dialogue_policy_revision

  STATUSES = %w[pending accepted rejected stale].freeze
  SHA = /\A[0-9a-f]{64}\z/

  validates :status, inclusion: { in: STATUSES }
  validates :policy_revision, numericality: { only_integer: true, greater_than: 0 }
  validates :knowledge_asset_revision, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :request_hmac, :response_hmac, :faq_hmac, format: { with: SHA }
  validates :candidate_body, presence: true, length: { maximum: AiKnowledgeAsset::MAX_CHARS }
  validate :review_timestamp_matches_status

  attr_readonly :room_id, :owner_id, :ai_dialogue_simulation_id, :ai_usage_reservation_id,
    :ai_knowledge_asset_id, :source_message_id, :ai_dialogue_policy_revision_id,
    :policy_revision, :knowledge_asset_revision, :request_hmac, :response_hmac,
    :faq_hmac, :candidate_body

  private

  def review_timestamp_matches_status
    errors.add(:reviewed_at, "must match proposal status") unless
      (status == "pending" && reviewed_at.nil?) || (STATUSES - ["pending"]).include?(status) && reviewed_at.present?
  end
end
