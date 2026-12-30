# frozen_string_literal: true

# One non-renewing period per pilot owner. Identifiers are retained for
# payment deduplication; raw bank data, documents and card details stay out.
class AiDialoguePaidPeriod < ApplicationRecord
  SHA = /\A[0-9a-f]{64}\z/
  attr_readonly :owner_id, :room_id, :customer_id, :payment_reference_sha256,
    :evidence_sha256, :amount_minor, :currency, :paid_at, :starts_at,
    :expires_at, :max_total_ticks, :max_turns

  validates :payment_reference_sha256, :evidence_sha256, format: {with: SHA}
  validates :currency, format: {with: /\A[A-Z]{3}\z/}
  validates :paid_at, :starts_at, :expires_at, presence: true
  validate :cancellation_once, on: :update
  before_destroy { throw :abort }

  def current_at?(now)
    cancelled_at.nil? && starts_at <= now && now < expires_at
  end

  private

  def cancellation_once
    if will_save_change_to_cancelled_at? &&
        (cancelled_at_in_database.present? || cancelled_at.nil? || cancelled_at < starts_at)
      errors.add(:cancelled_at, "cannot reopen or change a cancelled period")
    end
  end
end
