class Participant < ApplicationRecord
  belongs_to :user
  belongs_to :room

  validates :group_role, inclusion: { in: %w[owner member] },
    if: -> { room&.private_group? }
  validate :owner_role_matches_room
  after_commit :notify_context_membership_change, on: %i[create destroy]

  private

  def notify_context_membership_change
    # Also notify the departing account, whose old receipt cannot survive
    # membership deletion/rejoin. The room check skips public/deleted rooms.
    RoomInboxChannel.notify_ai_context(room_id: room_id, owner_id: user_id, shared: true)
    if destroyed? && (account = User.find_by(id: user_id))
      # A one-time account-only revocation signal clears stale receipts;
      # it carries no room identity and grants no future subscription access.
      ActionCable.server.broadcast(RoomInboxChannel.stream_name(account.id),
        { type: "ai_context_changed" })
    end
  rescue StandardError => error
    Rails.logger.warn("Membership invalidation delivery failed: #{error.class.name}")
  end

  def owner_role_matches_room
    return unless room&.private_group?

    if user_id == room.owner_id && group_role != "owner"
      errors.add(:group_role, "must be owner for the group creator")
    elsif user_id != room.owner_id && group_role == "owner"
      errors.add(:group_role, "is reserved for the group creator")
    end
  end
end
