# frozen_string_literal: true

module AiWorkspace
  # DIA4a.1: explicit synthetic owner takeover. An OFF revision is the
  # durable cancellation barrier for ALL runs of the old policy; only the
  # selected run receives a terminal journal event here. Other old runs
  # remain historical, not runnable. No automatic resumption or refunds.
  class DialogueOfflineControl
    Result = Struct.new(:policy_revision, :run, keyword_init: true)

    def takeover!(actor:, room:, id:, expected_revision:, expected_sequence:, confirmed:)
      raise Errors::Unauthorized unless Rails.env.test? && confirmed == true
      scope = DialogueOfflineScope.current
      raise Errors::Unauthorized unless scope && actor.is_a?(User) && actor.persisted? &&
        room.is_a?(Room) && room.persisted? && scope.actor_id == actor.id &&
        scope.room_id == room.id && scope.revision.eql?(expected_revision)
      raise Errors::InvalidSelection unless [id, expected_sequence].all? { |value|
        value.instance_of?(Integer) && value.positive?
      }

      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)
        # Do not require an active grant or AI readiness to STOP.
        # Savepoint owns both writes even if a caller rescues a failure.
        Room.transaction(requires_new: true) do
          current.lock!
          store = DialoguePolicyStore.new
          policy = store.read(actor: actor, room: current)
          raise DialoguePolicyStore::Conflict unless policy.revision == expected_revision && !policy.off?
          stopped = DialogueSimulationJournal.new.advance!(actor: actor, room: current,
            id: id, expected_revision: expected_revision, expected_sequence: expected_sequence,
            event: :pause, reason: "human_takeover")
          off = store.publish!(actor: actor, room: current,
            expected_revision: expected_revision, mode: "off", confirmed: true)
          Result.new(policy_revision: off.revision, run: stopped).freeze
        end
      end
    end
    # Explicitly configure a NEW policy after the scoped policy was stopped.
    # The old grant identifies history only; it cannot grant the new policy.
    # All settings are supplied again and validated by the canonical store.
    def resume!(actor:, room:, expected_off_revision:, confirmed:, mode:,
        allowed_peer_ids:, max_spend_ticks:, max_turns:, max_duration_seconds:,
        goal_revision:, schedule:, channel:, script:, instruction_revision: nil, knowledge_receipt: nil)
      raise Errors::Unauthorized unless Rails.env.test? && confirmed == true
      scope = DialogueOfflineScope.current
      raise Errors::Unauthorized unless scope && actor.is_a?(User) && actor.persisted? &&
        room.is_a?(Room) && room.persisted? && scope.actor_id == actor.id &&
        scope.room_id == room.id
      raise Errors::InvalidSelection unless expected_off_revision.eql?(scope.revision + 1) &&
        DialoguePolicy::MODES.include?(mode) && mode != "off"

      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)
        Room.transaction(requires_new: true) do
          current.lock!
          store = DialoguePolicyStore.new
          off = store.read(actor: actor, room: current)
          raise DialoguePolicyStore::Conflict unless off.off? && off.revision == expected_off_revision
          prior = AiDialoguePolicyRevision.find_by(room: current, user: actor, revision: scope.revision)
          unless prior && prior.mode != "off" &&
              prior.ai_dialogue_consent_events.exists?(id: scope.consent_event_id, granted: true,
                user_id: prior.peer_id, membership_id: prior.peer_membership_id)
            raise Errors::Unauthorized
          end

          store.publish!(actor: actor, room: current, expected_revision: off.revision,
            confirmed: true, mode: mode, allowed_peer_ids: allowed_peer_ids,
            max_spend_ticks: max_spend_ticks, max_turns: max_turns,
            max_duration_seconds: max_duration_seconds, goal_revision: goal_revision,
            schedule: schedule, channel: channel, script: script,
            instruction_revision: instruction_revision, knowledge_receipt: knowledge_receipt)
        end
      end
    end
  end
end
