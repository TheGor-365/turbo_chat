# frozen_string_literal: true

module AiWorkspace
  # The existing simulation journal is the transactional outbox for offline
  # planning: the source and its queue entry commit together. No new queue,
  # provider, ledger or Send; production is hard-disabled by OfflineScope.
  class DialogueTransactionalEventProducer
    def self.scoped?(message, scope = DialogueOfflineScope.current)
      scope && message.new_record? && message.room_id == scope.room_id &&
        !message.ai_assisted? && [nil, "manual"].include?(message.origin) &&
        (message.user_id != scope.actor_id || Rails.env.test?)
    end

    def persist(message:)
      scope = DialogueOfflineScope.current
      return yield unless self.class.scoped?(message, scope)

      # Start BEFORE Active Record enrolls the source in its save
      # transaction. An around_create savepoint is too late to own all
      # after_commit registrations (notably the notification callback).
      # Lock before INSERT to avoid FK lock upgrades against peer writers.
      Message.transaction(requires_new: true) do
        room = Room.lock.find_by(id: scope.room_id)
        result = yield
        if result && room && message.persisted?
          if message.user_id == scope.actor_id
            stop_for_manual_reply!(scope, room)
          else
            capture!(message, scope, room)
          end
        end
        result
      end
    end

    private

    # A real manual message in the synthetic test scope takes priority
    # over every pending automatic action in the old policy. Its INSERT
    # and OFF barrier commit together under the same room lock as claims.
    # No new policy is published on failed saves or stale scope.
    def stop_for_manual_reply!(scope, room)
      return unless Rails.env.test? && DialogueOfflineScope.current == scope
      actor = User.find_by(id: scope.actor_id)
      return unless actor && room.direct_message? && room.accessible_to?(actor)

      ActiveRecord::Base.uncached do
        store = DialoguePolicyStore.new
        policy = store.read(actor: actor, room: room)
        return unless policy.revision == scope.revision && !policy.off?
        store.publish!(actor: actor, room: room, expected_revision: policy.revision,
          mode: "off", confirmed: true)
      end
    end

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
