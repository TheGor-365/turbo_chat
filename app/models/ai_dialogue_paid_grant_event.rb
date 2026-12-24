# frozen_string_literal: true

# Append-only owner decisions; live pilot and test rehearsal are distinct. Policy owns actor/room; the historical
# activation and predecessor IDs are audit identities, not capabilities.
class AiDialoguePaidGrantEvent < ApplicationRecord
  belongs_to :ai_dialogue_policy_revision

  validates :origin, inclusion: {in: %w[test_rehearsal live_pilot]}
  validates :granted, inclusion: {in: [true, false]}
  validates :profile_fingerprint, format: {with: /\A[0-9a-f]{64}\z/}
  validates :expires_at, presence: true

  validate :live_policy_origin

  def readonly?
    persisted? || super
  end

  private

  def live_policy_origin
    return unless origin == "live_pilot"
    policy = ai_dialogue_policy_revision
    errors.add(:origin, :invalid) unless policy&.pilot_live? && policy.mode == "auto_limited"
  end
end
