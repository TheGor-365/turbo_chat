class MessageReaction < ApplicationRecord
  EMOJIS = %w[👍 ❤️ 😂 😮 🔥 🎉].freeze

  belongs_to :message, inverse_of: :message_reactions
  belongs_to :user

  validates :emoji, inclusion: { in: EMOJIS }
  # Duplicate reactions are constrained atomically by the database unique index.
  # Rails uniqueness validation would defeat create_or_find_by! on repeated clicks.
  validate :member_of_message_room

  # Register the same callback once for both events. Defining separate
  # after_create_commit/after_destroy_commit with the same method name can
  # override the first registration in Active Record.
  # Persist the recovery version in the SAME transaction as the reaction.
  # An after_commit touch can leave a committed reaction with its old version.
  after_create :advance_message_version
  after_destroy :advance_message_version
  after_commit :broadcast_reaction_change, on: %i[create destroy]

  private

  def member_of_message_room
    return if user.blank? || message.blank?
    errors.add(:message, "is not accessible") unless message.room.accessible_to?(user)
  end

  def advance_message_version
    return if destroyed_by_association

    # PostgreSQL serializes concurrent updates of this row. The expression
    # uses the stored version, not a cached model timestamp or app clock,
    # and advances even when the clock repeats or moves backwards.
    Message.where(id: message_id).update_all(
      updated_at: Arel.sql("GREATEST(updated_at + INTERVAL '1 microsecond', clock_timestamp() AT TIME ZONE 'UTC')")
    )
  end

  def broadcast_reaction_change
    # Reload the committed version and associations. On cascading message
    # deletion there is no message left to replace in the recipients' DOM.
    current = Message.find_by(id: message_id)
    current&.broadcast_reactions_changed
  end
end
