class Message < ApplicationRecord
  MAX_BODY_LENGTH = 5_000
  MAX_ATTACHMENTS = 5
  MAX_ATTACHMENT_BYTES = 5.megabytes
  ALLOWED_CONTENT_TYPES = %w[image/jpeg image/png image/webp application/pdf text/plain text/markdown audio/webm video/webm].freeze

  belongs_to :user
  belongs_to :room
  has_many :ai_evidence_review_events, dependent: :delete_all
  belongs_to :reply_to, class_name: "Message", optional: true
  has_many :replies, class_name: "Message", foreign_key: :reply_to_id, dependent: :nullify, inverse_of: :reply_to
  has_many :message_reactions, dependent: :destroy, inverse_of: :message
  has_many :notifications, dependent: :destroy
  has_many_attached :attachments, dependent: :destroy

  validate :body_or_attachments_present
  validates :body, length: { maximum: MAX_BODY_LENGTH }
  validate :attachment_constraints
  validate :author_is_room_member
  validate :reply_stays_in_room

  after_create_commit do
    update_parent_room
    broadcast_recipients.each do |recipient|
      # Persist before signaling; repeated callbacks cannot duplicate events.
      Notification.record_message!(self, recipient) unless recipient.id == user_id
      Turbo::StreamsChannel.broadcast_append_to [room, recipient],
        targets: room.message_stream_target,
        partial: "messages/message",
        locals: { message: self, viewer: recipient }
      RoomInboxChannel.notify(recipient)
    end
  end

  after_update_commit :broadcast_updated_message, if: :saved_change_to_body?
  after_destroy_commit :broadcast_removed_message

  # Put the scoped savepoint outside Active Record's own save transaction.
  # Its rollback must also discard the record's after_commit registrations.
  def save(**options, &block)
    return super unless AiWorkspace::DialogueTransactionalEventProducer.scoped?(self)

    AiWorkspace::DialogueTransactionalEventProducer.new.persist(message: self) do
      super(**options, &block)
    end
  end

  def save!(**options, &block)
    return super unless AiWorkspace::DialogueTransactionalEventProducer.scoped?(self)

    AiWorkspace::DialogueTransactionalEventProducer.new.persist(message: self) do
      super(**options, &block)
    end
  end

  def chat_attachment(index)
    return unless attachments.attached?

    attachment = attachments[index]
    return unless attachment
    return attachment.variant(resize_to_limit: [150, 150]).processed if attachment.image?

    attachment
  end

  # Reactions are viewer-specific, so each authorized participant receives
  # a separately rendered replacement of the original message.
  def broadcast_reactions_changed
    broadcast_updated_message
  end

  def update_parent_room
    # A caller's Room association can retain unsaved or rolled-back messages.
    # Updating that instance may autosave them as a side effect of this
    # after_commit callback. Refresh only the persisted parent via a fresh
    # instance, preserving its normal update callbacks for public rooms.
    Room.find(room_id).update(last_message_at: Time.current)
  end

  private

  def broadcast_recipients
    # Resolve membership and cohort policy from fresh persisted state. A
    # callback may run after another session revoked access or quarantined
    # a historical room under the independent pilot boundary.
    fresh_room = Room.find_by(id: room_id)
    return [] unless fresh_room

    candidates = if fresh_room.is_private?
      fresh_room.participants.includes(:user).map(&:user)
    else
      fresh_room.joined_users.includes(:user).to_a
    end

    candidates.compact.uniq.select { |recipient| fresh_room.accessible_to?(recipient) }
  end

  def broadcast_updated_message
    broadcast_recipients.each do |recipient|
      broadcast_replace_to [room, recipient],
        target: "message_#{id}",
        partial: "messages/message",
        locals: { message: self, viewer: recipient }
    end
  end

  def broadcast_removed_message
    broadcast_recipients.each do |recipient|
      broadcast_remove_to [room, recipient], target: "message_#{id}"
      RoomInboxChannel.notify(recipient)
    end
  end

  def body_or_attachments_present
    errors.add(:base, "Message cannot be blank") if body.blank? && attachments.blank?
  end

  def author_is_room_member
    return if user.blank? || room.blank?
    errors.add(:room, "is not accessible") unless room.accessible_to?(user)
  end

  def reply_stays_in_room
    return if reply_to_id.blank?

    if reply_to.nil? || reply_to.room_id != room_id || (persisted? && reply_to_id == id)
      errors.add(:reply_to, "must refer to a message in the same conversation")
    end
  end

  def attachment_constraints
    return if attachments.blank?

    errors.add(:attachments, "too many files") if attachments.size > MAX_ATTACHMENTS
    attachments.each do |attachment|
      blob = attachment.blob
      next unless blob

      errors.add(:attachments, "file exceeds 5 MB") if blob.byte_size > MAX_ATTACHMENT_BYTES
      errors.add(:attachments, "type is not allowed") unless ALLOWED_CONTENT_TYPES.include?(blob.content_type)
    end
  end
end
