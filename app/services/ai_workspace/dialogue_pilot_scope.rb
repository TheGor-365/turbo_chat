# frozen_string_literal: true

require "digest"

module AiWorkspace
  # Server-owned, one private DM only. Absent/malformed configuration is OFF.
  # The epoch is an operator-generated nonsecret identifier; rotate it
  # when re-enabling after a kill switch. It binds every new reviewed policy.
  class DialoguePilotScope
    ENV_KEY = "DIALOGUE_LIVE_PILOT_SCOPE"
    FORMAT = /\A([1-9]\d{0,15}):([1-9]\d{0,15}):([1-9]\d{0,15}):([0-9a-f]{32})\z/
    MAX_ID = 9_007_199_254_740_991
    Scope = Struct.new(:room_id, :owner_id, :customer_id, :fingerprint, keyword_init: true)

    def self.current
      return unless Rails.env.production?
      raw = ENV[ENV_KEY]
      match = FORMAT.match(raw.to_s)
      return unless match
      room_id, owner_id, customer_id = match.captures.first(3).map(&:to_i)
      return unless [room_id, owner_id, customer_id].all? { |id| id <= MAX_ID } && owner_id != customer_id
      # Membership alone cannot distinguish a swapped owner and customer.
      # A configured admission boundary can only narrow the live AI scope.
      cohort = ENV[PilotCohortAccess::ENV_KEY]
      return if cohort && cohort != [room_id, owner_id, customer_id].join(":")

      Scope.new(room_id: room_id, owner_id: owner_id, customer_id: customer_id,
        fingerprint: Digest::SHA256.hexdigest("turbo-chat/dialogue-live-pilot/v1:" + raw).freeze).freeze
    end

    # Called under the canonical room lock. Caller-selected IDs are not
    # an authorization; compare actual persisted DM membership and role.
    def self.authorize!(actor:, room:, role:)
      scope = current
      raise Errors::Unauthorized unless scope && [:owner, :customer].include?(role) &&
        actor.is_a?(User) && actor.persisted? && User.exists?(actor.id) &&
        room.is_a?(Room) && room.persisted? && room.id == scope.room_id &&
        room.direct_message? && actor.id == (role == :owner ? scope.owner_id : scope.customer_id) &&
        room.participants.order(:user_id).lock("FOR SHARE").pluck(:user_id) == [scope.owner_id, scope.customer_id].sort &&
        room.accessible_to?(actor)
      scope
    end
  end
end
