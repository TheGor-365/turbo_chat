# frozen_string_literal: true

module AiWorkspace
  # Bounded worker invocation; safe to restart with no in-memory cursor.
  # The poller performs each transition under the existing room transaction.
  # No loop across tenants, actual provider calls, Send, or queue adapter.
  class DialogueOfflineWorker
    MAX_STEPS = 16

    def run_batch!(limit: MAX_STEPS)
      unless limit.instance_of?(Integer) && limit.between?(1, MAX_STEPS)
        raise Errors::InvalidSelection, "Invalid offline worker batch."
      end
      scope = DialogueOfflineScope.current
      raise Errors::Unauthorized unless scope
      actor = User.find_by(id: scope.actor_id)
      room = Room.find_by(id: scope.room_id)
      raise Errors::Unauthorized unless actor && room&.direct_message? && room.accessible_to?(actor)

      results = []
      limit.times do
        break unless DialogueOfflineScope.current == scope
        result = DialogueOfflinePoller.new.tick!(actor: actor, room: room, confirmed: true, scope: scope)
        break unless result
        results << result
      end
      results.freeze
    end
  end
end
