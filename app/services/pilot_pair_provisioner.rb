# frozen_string_literal: true

# Internal first-pilot bootstrap during an approved maintenance window.
# No invitation, session or AI grant. Configure and verify the returned cohort
# on all processes before issuing any access link.
class PilotPairProvisioner
  class Refused < StandardError; end

  def self.call(owner_email:, customer_email:)
    emails = [owner_email, customer_email].map do |value|
      raise Refused unless value.is_a?(String) && value.ascii_only? &&
        value.bytesize <= 254 && value.match?(/\A[a-zA-Z0-9_+.-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}\z/)

      value.downcase
    end
    raise Refused if emails.uniq.size != 2 || PilotCohortAccess.new.configured?

    User.transaction(requires_new: true) do
      # Serialize even with ordinary inserts. Refuse an active writer.
      User.connection.execute("LOCK TABLE users, rooms IN SHARE ROW EXCLUSIVE MODE NOWAIT")
      raise Refused if User.exists? || Room.exists?

      owner, customer = emails.map do |email|
        User.create!(email: email, role: :user, password: SecureRandom.hex(32))
      end
      ids = [owner.id, customer.id].sort
      room = Room.create_private_room([owner, customer], "private_#{ids.join('_')}")
      setting = [room.id, owner.id, customer.id].join(":")
      cohort = PilotCohortAccess.new(setting)
      raise Refused unless cohort.existing_direct_room(owner, customer) == room

      setting
    end
  end
end
