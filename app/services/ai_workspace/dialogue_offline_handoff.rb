# frozen_string_literal: true

module AiWorkspace
  # DIA3c.3c: explicit offline handoff, not a fact-approval mechanism.
  # The current source inventory cannot establish arbitrary semantic
  # predicates. Never feed model booleans or a personal stance into the
  # journal's synthetic validation/goal completion path.
  class DialogueOfflineHandoff
    def record!(actor:, room:, evidence:, body:, confirmed:)
      raise Errors::Unauthorized unless Rails.env.test? && confirmed == true
      scope = DialogueOfflineScope.current
      raise Errors::Unauthorized unless scope && actor.is_a?(User) && actor.persisted? &&
        room.is_a?(Room) && room.persisted? && actor.id == scope.actor_id && room.id == scope.room_id
      raise Errors::InvalidSelection unless evidence.instance_of?(DialogueEvidenceObservation::Snapshot)

      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)
        current.with_lock do
          # Serialize this conservative stop against ordinary dependency
          # edits. No external call is made while holding these locks.
          raise Errors::Unauthorized unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          Participant.where(room_id: current.id).order(:id).select(:id).lock("FOR SHARE").load
          AiRoomContextConsent.where(room_id: current.id).order(:id).select(:id).lock("FOR SHARE").load
          raise Errors::InvalidSelection unless current.messages.where(id: evidence.source_message_id)
            .select(:id).lock("FOR SHARE").first

          # Recompute from the raw untrusted result and canonical DB state;
          # never accept a caller-supplied Result, reason or fact map.
          result = DialogueStructuredOutput.new.validate!(actor: actor, room: current,
            evidence: evidence, body: body)
          raise Errors::InvalidSelection unless %i[handoff ask_planned].include?(result.status)
          reason = result.reason.to_s
          raise Errors::InvalidSelection unless DialogueConfiguration::REQUIRED_ESCALATIONS.include?(reason)

          # Even ask_planned is a human handoff here; no question is sent.
          # Journal CAS makes a second use of the same evidence stale.
          DialogueSimulationJournal.new.advance!(actor: actor, room: current,
            id: evidence.run_id, expected_revision: evidence.policy_revision,
            expected_sequence: evidence.sequence, event: :escalate, reason: reason)
        end
      end
    end
  end
end
