class GuestVisit < ApplicationRecord
  belongs_to :operator, class_name: "User"
  belongs_to :visitor, class_name: "User"
  belongs_to :room

  LIFETIME = 2.hours
  MAX_TEXT = 1000

  # Synthetic release only. Never expand the restricted pilot cohort.
  def self.available?
    (Rails.env.development? || Rails.env.test?) && !PilotCohortAccess.new.configured?
  end

  # Guest permissions are for local review only, even in development with live keys.
  def self.guest_room?(room)
    room.is_a?(Room) && room.persisted? && table_exists? && exists?(room_id: room.id)
  end

  def self.open_for!(operator, digest)
    # Serialize first messages from two tabs without creating orphan identities.
    operator.with_lock do
      find_by(key_digest: digest, operator: operator) || begin
        actor = User.create!(email: SecureRandom.hex(20) + User::GUEST_SUFFIX,
          password: SecureRandom.hex(32), share_presence: false,
          display_name: "Guest " + SecureRandom.hex(4))
        pair = [operator, actor].sort_by(&:id)
        dm = Room.create_private_room(pair, "private_#{pair.map(&:id).join('_')}")
        create!(operator: operator, visitor: actor, room: dm, key_digest: digest,
          expires_at: LIFETIME.from_now)
      end
    end
  end

  def active?
    self.class.available? && !revoked_at && expires_at.future? &&
      visitor.guest_identity? && !operator.guest_identity? && room.direct_message? &&
      room.participants.order(:user_id).pluck(:user_id) == [operator_id, visitor_id].sort &&
      room.accessible_to?(visitor) && room.accessible_to?(operator)
  end

  def verify!
    raise ActiveRecord::RecordNotFound unless active?
  end

  def revoke!
    with_lock do
      verify!
      GuestAssistantChoice.new(self).withdraw!
      update!(revoked_at: Time.current)
    end
  end

  def transcript
    with_lock do
      verify!
      room.messages.where(user_id: [visitor_id, operator_id], ai_assisted: false,
        origin: [nil, "manual"]).where.not(body: [nil, ""]).order(id: :desc).limit(50)
        .pluck(:user_id, :body).reverse.map { |author, body| [author == visitor_id, body] }
    end
  end
end
