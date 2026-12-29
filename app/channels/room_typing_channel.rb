# Ephemeral direct-message typing signals. Unlike chat messages, this data is
# never written to PostgreSQL, cached as a draft, or shared globally.
class RoomTypingChannel < ApplicationCable::Channel
  MAX_SIGNALS_PER_MINUTE = 60

  def subscribed
    @room = Room.find_by(id: params[:room_id])
    return reject unless @room&.direct_message? && @room.accessible_to?(current_user)

    stream_from self.class.stream_name(@room.id, current_user.id)
  end

  # Ignore client-supplied user IDs, room IDs, text, and arbitrary payloads.
  # Resolve sender and recipients from the authenticated ActionCable session.
  def typing
    broadcast_indicator("typing")
  end

  def stopped
    broadcast_indicator("stopped")
  end

  def self.stream_name(room_id, recipient_id)
    "room-typing:#{room_id}:user:#{recipient_id}"
  end

  private

  def broadcast_indicator(event)
    # Re-read the room and both sides of membership for every event. An
    # established socket must not outlive cohort or participant revocation.
    room = Room.find_by(id: @room&.id)
    return unless room&.direct_message? && room.accessible_to?(current_user)

    throttled = RequestThrottle.exceeded?(
      scope: "dm-typing", identity: "user:#{current_user.id}:room:#{room.id}",
      limit: MAX_SIGNALS_PER_MINUTE, period: 60.seconds
    )
    return if throttled

    recipients = room.participants.includes(:user).filter_map(&:user)
      .uniq.select { |recipient| recipient.id != current_user.id && room.accessible_to?(recipient) }
    recipients.each do |recipient|
      ActionCable.server.broadcast(
        self.class.stream_name(room.id, recipient.id),
        { type: event, room_id: room.id, user_id: current_user.id }
      )
    end
  end
end
