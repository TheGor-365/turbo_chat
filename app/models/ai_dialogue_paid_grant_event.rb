# frozen_string_literal: true

# Append-only rehearsal evidence. Policy owns actor/room; the historical
# activation and predecessor IDs are audit identities, not capabilities.
class AiDialoguePaidGrantEvent < ApplicationRecord
  belongs_to :ai_dialogue_policy_revision

  validates :origin, inclusion: {in: ["test_rehearsal"]}
  validates :granted, inclusion: {in: [true, false]}
  validates :profile_fingerprint, format: {with: /\A[0-9a-f]{64}\z/}
  validates :expires_at, presence: true

  def readonly?
    persisted? || super
  end
end
