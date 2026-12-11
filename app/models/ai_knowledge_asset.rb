# frozen_string_literal: true

require "digest"

# Deliberately not a chat attachment, copied transcript or generated output.
# A new/edited text is private until its author explicitly shares that version.
class AiKnowledgeAsset < ApplicationRecord
  MAX_CHARS = 2_400
  MAX_BYTES = 9_600

  belongs_to :room
  belongs_to :owner, class_name: "User"
  belongs_to :shared_membership, class_name: "Participant", optional: true

  attr_readonly :room_id, :owner_id
  before_validation :normalize_body
  validate :private_current_owner
  validate :valid_share
  after_commit :notify_context_change, on: %i[create update destroy]

  def self.normalize!(value)
    parsed = AiWorkspace::Preprocessors::Text.call(value)
    text = parsed.text.strip
    unless parsed.warnings.empty? && text.length.between?(1, MAX_CHARS) &&
        text.bytesize <= MAX_BYTES &&
        !text.match?(RoomAiInstructionRevision::INVALID_CONTROLS) &&
        !text.match?(RoomAiInstructionRevision::POSSIBLE_SECRET)
      raise AiWorkspace::Errors::InvalidSelection, "Invalid or sensitive knowledge text."
    end
    text
  end

  private

  def notify_context_change
    return unless destroyed? || (previous_changes.keys & %w[id body body_sha256 shared_membership_id lock_version]).any?

    # An edit/revoke of a previously shared asset must also invalidate the
    # old readers. A never-shared owner draft is not a peer event.
    shared = shared_membership_id.present? ||
      (!destroyed? && previous_changes.fetch("shared_membership_id", []).first.present?)
    RoomInboxChannel.notify_ai_context(room_id: room_id, owner_id: owner_id, shared: shared)
  end

  def normalize_body
    self.body = self.class.normalize!(body)
    self.body_sha256 = Digest::SHA256.hexdigest(body)
    self.shared_membership_id = nil if new_record? || will_save_change_to_body?
  rescue AiWorkspace::Errors::InvalidSelection
    errors.add(:body, "is invalid or sensitive")
  end

  def private_current_owner
    unless room&.is_private? && room.participants.exists?(user_id: owner_id)
      errors.add(:owner, "must be a current private-room participant")
    end
  end

  def valid_share
    return unless shared_membership_id
    unless Participant.exists?(id: shared_membership_id, room_id: room_id, user_id: owner_id)
      errors.add(:shared_membership, "must belong to the owner in this room")
    end
  end
end
