# frozen_string_literal: true

module AiWorkspace
  # Optional after-commit intake for one explicitly scoped non-production
  # conversation. No message body, attachment, provider or ledger access.
  # Durability starts at journal commit; a crash before that commit can lose
  # the callback. A transactional outbox/recovery proof is a separate gate.
  class DialogueCommittedEventProducer
    def call(message:)
      scope = DialogueOfflineScope.current
      return unless scope && message.is_a?(Message) && message.persisted? &&
        message.room_id == scope.room_id && message.user_id != scope.actor_id &&
        !message.ai_assisted? && [nil, "manual"].include?(message.origin)

      source_version = message.updated_at.utc.iso8601(6)
      actor = User.find_by(id: scope.actor_id)
      room = Room.find_by(id: scope.room_id)
      return unless actor && room&.direct_message? && room.accessible_to?(actor)

      ActiveRecord::Base.uncached do
        room.with_lock do
          next unless DialogueOfflineScope.current_policy(scope, actor, room)
          intake = DialogueInboundIntake.new
          receipt = intake.capture(actor: actor, room: room, source_message_id: message.id,
            expected_revision: scope.revision, confirmed: true)
          next unless receipt.consent_event_id == scope.consent_event_id &&
            receipt.source_version == source_version
          intake.accept!(actor: actor, room: room, receipt: receipt)
        end
      end
    rescue Errors::InvalidSelection, Errors::Unauthorized, Errors::ConsentRequired,
      DialogueSimulationJournal::Conflict, DialoguePolicyStore::Conflict
      nil
    rescue ActiveRecord::ActiveRecordError
      # The original message is already committed. Do not leak IDs, text,
      # SQL, credentials or exception detail to logs or the chat response.
      Rails.logger.warn("dialogue_offline_intake_failed")
      nil
    end
  end
end
