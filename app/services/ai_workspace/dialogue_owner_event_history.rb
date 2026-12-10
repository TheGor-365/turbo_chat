# frozen_string_literal: true

module AiWorkspace
  # DIA4a.3b.2a: reconstruct recorded offline owner events from immutable
  # source rows. Not an outbox, delivery receipt, or authorization to send.
  # Separate cursors: policy revisions and simulation event IDs are distinct
  # ordered streams; consumers must not use either as a message read cursor.
  class DialogueOwnerEventHistory
    MAX_PAGE = 100
    MAX_EVENT_ID = 9_223_372_036_854_775_807
    MAX_REVISION = 2_147_483_647
    STOP_KINDS = {"escalate" => "escalated", "fail" => "failed"}.freeze
    Page = Struct.new(:mode_changes, :simulation_events, :next_revision,
      :next_event_id, :more_revisions, :more_events, keyword_init: true)

    def read(actor:, room:, after_revision: 0, after_event_id: 0, limit: 50)
      unless Rails.env.test? && actor.is_a?(User) && actor.persisted? &&
          room.is_a?(Room) && room.persisted?
        raise Errors::Unauthorized
      end
      unless valid_integer?(after_revision, 0, MAX_REVISION) &&
          valid_integer?(after_event_id, 0, MAX_EVENT_ID) &&
          valid_integer?(limit, 1, MAX_PAGE)
        raise Errors::InvalidSelection
      end

      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message?
        current.with_lock do
          # Room lock serializes canonical writers; lock the actual current
          # membership too, since membership deletion need not lock the room.
          unless current.direct_message? && User.exists?(actor.id) &&
              current.participants.lock.find_by(user_id: actor.id)
            raise Errors::Unauthorized
          end
          policies = AiDialoguePolicyRevision.where(room_id: current.id, user_id: actor.id)
          revisions = policies.where("revision > ?", after_revision).order(:revision)
            .limit(limit + 1).pluck(:id, :revision, :mode)
          events = AiDialogueSimulationEvent.joins(ai_dialogue_simulation: :ai_dialogue_policy_revision)
            .where(ai_dialogue_policy_revisions: {room_id: current.id, user_id: actor.id})
            .where(event: STOP_KINDS.keys)
            .where("ai_dialogue_simulation_events.id > ?", after_event_id)
            .order("ai_dialogue_simulation_events.id ASC").limit(limit + 1)
            .pluck("ai_dialogue_simulation_events.id", "ai_dialogue_simulation_id",
              "ai_dialogue_policy_revisions.revision", "event", "state", "reason")
          revision_page = revisions.first(limit)
          event_page = events.first(limit)
          changes = revision_page.filter_map do |id, revision, mode|
            previous = revision == 1 ? "off" : policies.where(revision: revision - 1).pick(:mode)
            unless DialoguePolicy::MODES.include?(previous) && DialoguePolicy::MODES.include?(mode)
              raise Errors::InvalidSelection, "Invalid recorded policy history."
            end
            next if previous == mode
            {event_key: "dialogue-policy:#{id}".freeze, kind: :mode_change,
              policy_revision: revision, old_mode: previous.freeze, new_mode: mode.freeze,
              new_consent_required_at_publication: mode != "off",
              origin: :offline, status: :recorded}.freeze
          end
          stops = event_page.map do |id, run_id, revision, event, state, reason|
            unless STOP_KINDS[event] == state && DialogueConfiguration::REQUIRED_ESCALATIONS.include?(reason)
              raise Errors::InvalidSelection, "Invalid recorded simulation event."
            end
            {event_key: "dialogue-simulation-event:#{id}".freeze,
              kind: event == "escalate" ? :simulation_escalation : :simulation_failure,
              policy_revision: revision, simulation_id: run_id, reason: reason.freeze,
              origin: :offline, status: :recorded}.freeze
          end
          Page.new(mode_changes: changes.freeze, simulation_events: stops.freeze,
            next_revision: revision_page.last&.fetch(1) || after_revision,
            next_event_id: event_page.last&.first || after_event_id,
            more_revisions: revisions.length > limit, more_events: events.length > limit).freeze
        end
      end
    end

    private

    def valid_integer?(value, min, max)
      value.instance_of?(Integer) && value.between?(min, max)
    end
  end
end
