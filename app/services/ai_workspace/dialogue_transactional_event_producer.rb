# frozen_string_literal: true

module AiWorkspace
  # The existing simulation journal is the transactional outbox for offline
  # planning: the source and its queue entry commit together. No new queue,
  # provider, ledger or Send; production is hard-disabled by OfflineScope.
  class DialogueTransactionalEventProducer
    def around_create(message:)
      scope = DialogueOfflineScope.current
      return yield unless scope && message.room_id == scope.room_id &&
        message.user_id != scope.actor_id && !message.ai_assisted? &&
        [nil, "manual"].include?(message.origin)

      # Acquire the shared room lock BEFORE the source INSERT (and its FK
      # lock). Hold it through the source and journal writes. A savepoint
      # also rolls back this source if an outer caller rescues a write error.
      Message.transaction(requires_new: true) do
        room = Room.lock.find_by(id: scope.room_id)
        result = yield
        capture!(message, scope, room) if room && message.persisted?
        result
      end
    end

    private

    def capture!(message, scope, room)
      actor = User.find_by(id: scope.actor_id)
      return unless actor && room.direct_message? && room.accessible_to?(actor)

      ActiveRecord::Base.uncached do
        # Expected eligibility rejection must not leave a partial journal.
        # Unexpected database failures propagate to abort the scoped source
        # write, rather than acknowledge a message with a lost queue entry.
        Message.transaction(requires_new: true) do
          next unless DialogueOfflineScope.current_policy(scope, actor, room)
          intake = DialogueInboundIntake.new
          receipt = intake.capture(actor: actor, room: room, source_message_id: message.id,
            expected_revision: scope.revision, confirmed: true)
          next unless receipt.consent_event_id == scope.consent_event_id &&
            receipt.source_version == message.updated_at.utc.iso8601(6)
          intake.accept!(actor: actor, room: room, receipt: receipt)
        end
      end
    rescue Errors::InvalidSelection, Errors::Unauthorized, Errors::ConsentRequired
      nil
    end
  end
end
