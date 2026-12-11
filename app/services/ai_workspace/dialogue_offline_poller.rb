# frozen_string_literal: true

module AiWorkspace
  # DIA3b1: one short, database-only offline step. Explicit operator/owner
  # invocation; not a daemon, scheduled job or actual context compilation.
  # No lease necessary for this slice: the room lock spans the complete
  # transaction, so a crashed process rolls back its unfinished transition.
  class DialogueOfflinePoller
    NEXT_EVENTS = {"queue_planned" => :plan_context, "context_planned" => :policy_checked}.freeze
    LATEST_ONLY = <<~SQL.squish.freeze
      NOT EXISTS (
        SELECT 1 FROM ai_dialogue_simulation_events newer
        WHERE newer.ai_dialogue_simulation_id = ai_dialogue_simulation_events.ai_dialogue_simulation_id
          AND newer.sequence > ai_dialogue_simulation_events.sequence
      )
    SQL

    def tick!(actor:, room:, confirmed: false, scope: nil)
      unless confirmed.equal?(true) && actor.is_a?(User) && actor.persisted? &&
          User.exists?(actor.id) && room.is_a?(Room) && room.persisted?
        raise Errors::Unauthorized
      end

      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)
        current.with_lock do
          raise Errors::Unauthorized unless current.direct_message? && current.accessible_to?(actor)
          # FIFO within the owner's room by committed journal insertion ID.
          # Select only each run's last event. No stale queue entry can
          # rearm a terminal run or an already checked policy.
          pending = AiDialogueSimulationEvent.joins(ai_dialogue_simulation: :ai_dialogue_policy_revision)
            .where(ai_dialogue_policy_revisions: {room_id: current.id, user_id: actor.id})
            .where.not(ai_dialogue_policy_revisions: {publication_origin: "product_setup"})
            .where(ai_dialogue_simulations: {activation_event_id: nil})
            .where(state: NEXT_EVENTS.keys)
            .where(LATEST_ONLY)
          if scope
            policy = DialogueOfflineScope.current_policy(scope, actor, current)
            next nil unless policy
            pending = pending.where(ai_dialogue_simulations: {
              ai_dialogue_policy_revision_id: policy.id, consent_event_id: scope.consent_event_id})
            # Trailing debounce for a burst of accepted events; no aggregation
            # or synthetic fact inference. A continuous burst can expire work
            # under its existing duration bound rather than force a dispatch.
            newest = pending.maximum("ai_dialogue_simulations.created_at")
            next nil if newest && Time.current - newest < 2.seconds
          end
          latest = pending.order(:ai_dialogue_simulation_id).first
          next nil unless latest

          run = latest.ai_dialogue_simulation
          journal = DialogueSimulationJournal.new
          snapshot = journal.read(actor: actor, room: current, id: run.id)
          journal.advance!(actor: actor, room: current, id: run.id,
            expected_revision: snapshot.policy_revision, expected_sequence: snapshot.sequence,
            event: NEXT_EVENTS.fetch(latest.state))
        end
      end
    end
  end
end
