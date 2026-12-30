# frozen_string_literal: true

# PostgreSQL record of a budget reservation. This is not permission to invoke
# a provider; actual inference still requires separate ACL and consent gates.
class AiUsageReservation < ApplicationRecord
  STATES = %w[reserved uncertain settled].freeze
  PURPOSES = %w[beautify contextual_answer reply_proposal reply_unattended conversation_outcome translation].freeze
  SHA = /\A[0-9a-f]{64}\z/

  belongs_to :user
  belongs_to :room

  validates :request_key_hash, format: { with: SHA }, uniqueness: true
  validates :operation_fingerprint, format: { with: SHA }, allow_nil: true
  validates :purpose, inclusion: { in: PURPOSES }
  validates :state, inclusion: { in: STATES }
  validates :reserved_ticks, numericality: { only_integer: true, greater_than: 0 }
  validates :allocated_ticks, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :actual_ticks, numericality: { only_integer: true, greater_than_or_equal_to: 0 },
    allow_nil: true
  validates :day_utc, :month_utc, presence: true
  validate :settlement_consistency
  validate :live_dispatch_identity_immutable, on: :update
  validate :live_response_observation_immutable, on: :update

  # Identity and scope are immutable. State/cost may change only in the ledger.
  attr_readonly :request_key_hash, :user_id, :room_id, :purpose,
    :reserved_ticks, :day_utc, :month_utc, :operation_fingerprint, :dialogue_simulation_id,
    :product_evidence_fingerprint, :live_paid_grant_event_id, :paid_period_id

  LIVE_RESPONSE_COLUMNS = %i[live_response_observed_at live_response_origin live_response_status
    live_response_receipt_hmac live_provider_response_id_hmac live_structured_response_hmac
    live_response_input_tokens live_response_output_tokens live_response_cost_ticks
    live_tls_peer_sha256 live_tls_body_hmac live_tls_exchange_hmac live_response_retention].freeze

  private

  def live_dispatch_identity_immutable
    %i[live_dispatch_intent_at live_dispatch_request_hmac live_dispatch_evidence_fingerprint].each do |attribute|
      next unless has_attribute?(attribute) && attribute_in_database(attribute).present?
      errors.add(attribute, "cannot change recorded live intent") if will_save_change_to_attribute?(attribute)
    end
  end

  # Includes optional nil fields: an absent ID or structured digest cannot
  # be filled in later to turn an observation into a stronger receipt.
  def live_response_observation_immutable
    return unless has_attribute?(:live_response_observed_at) && attribute_in_database(:live_response_observed_at).present?
    LIVE_RESPONSE_COLUMNS.each do |attribute|
      next unless has_attribute?(attribute)
      errors.add(attribute, "cannot change recorded live response observation") if will_save_change_to_attribute?(attribute)
    end
  end

  def settlement_consistency
    if has_attribute?(:live_dispatch_intent_at) && live_dispatch_intent_at.present?
      if attribute_in_database(:state) == "settled" &&
          %i[state actual_ticks allocated_ticks settled_at uncertain_at].any? { |key| will_save_change_to_attribute?(key) }
        errors.add(:state, "cannot reopen a settled live response")
      end
      if state == "settled"
        unless has_attribute?(:live_tls_exchange_hmac) && live_tls_exchange_hmac.present? &&
            live_response_origin == "http_observed" && live_response_cost_ticks&.positive? &&
            actual_ticks == live_response_cost_ticks && settled_at && live_response_observed_at &&
            settled_at >= live_response_observed_at &&
            AiWorkspace::DialoguePaidRequestBinding.live_response_observation_integrity_valid?(self)
          errors.add(:actual_ticks, "requires exact verified live response evidence")
        end
      end
    end
    if state == "settled"
      errors.add(:actual_ticks, "required") if actual_ticks.nil?
      errors.add(:allocated_ticks, "must equal actual cost") if
        actual_ticks && allocated_ticks != actual_ticks
    elsif actual_ticks.present?
      errors.add(:actual_ticks, "must remain unknown until settled")
    elsif allocated_ticks != reserved_ticks
      errors.add(:allocated_ticks, "must retain reservation while cost is unknown")
    end
  end
end
