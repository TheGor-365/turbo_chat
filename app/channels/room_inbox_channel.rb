# Per-account synchronization signals for the conversation list. Never send
# message bodies, peer identities, or a client-selected user/room identifier.
# The browser fetches an ACL-checked snapshot after each small signal.
class RoomInboxChannel < ApplicationCable::Channel
  def subscribed
    return reject unless current_user

    stream_from self.class.stream_name(current_user.id)
  end

  def self.stream_name(user_id)
    "room-inbox:user:#{user_id}"
  end

  def self.notify(user)
    return unless user&.persisted?

    ActionCable.server.broadcast(stream_name(user.id), { type: "changed" })
  end

  # Post-commit invalidation only. Private edits notify their owner alone;
  # a shared version change or membership/consent change may invalidate
  # every current member's receipt. No room/asset ID, text or revision on wire.
  def self.notify_ai_context(room_id:, owner_id:, shared:)
    return unless Room.where(id: room_id, is_private: true).exists?

    room = Room.find_by(id: room_id)
    return unless room&.is_private?

    ids = if shared
      room.participants.includes(:user).filter_map(&:user)
        .select { |user| room.accessible_to?(user) }.map(&:id)
    else
      []
    end
    owner = User.find_by(id: owner_id)
    ids << owner.id if owner&.persisted? && room.accessible_to?(owner)
    ids.uniq.each do |id|
      ActionCable.server.broadcast(stream_name(id), { type: "ai_context_changed" })
    end
  rescue StandardError => error
    # Commit has already happened. Never make the client retry a committed
    # mutation because a transient signal failed. HTTP authorization and
    # signed request/Send revalidation remain authoritative.
    Rails.logger.warn("AI context invalidation delivery failed: #{error.class.name}")
  end

  # Membership invalidation is private to each existing room member's own
  # inbox stream. Never put a room ID, roster or personal data on the wire.
  def self.notify_membership(room)
    room.participants.includes(:user).each do |participant|
      user = participant.user
      next unless user&.persisted? && room.accessible_to?(user)

      ActionCable.server.broadcast(stream_name(user.id),
        { type: "membership_changed" })
    end
  end
end
