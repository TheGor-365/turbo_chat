# frozen_string_literal: true

module AiWorkspace
  # Reconstruct recorded offline owner events from immutable source rows.
  # Neither history nor a receipt authorizes spend, provider access or Send.
  class DialogueOwnerEventHistory
    MAX_PAGE = 100
    MAX_EVENT_ID = 9_223_372_036_854_775_807
    MAX_REVISION = 2_147_483_647
    KEY = /\A(dialogue-policy|dialogue-simulation-event):([1-9][0-9]{0,18})\z/
    STOP_KINDS = {"escalate" => "escalated", "fail" => "failed"}.freeze
    Page = Struct.new(:mode_changes, :simulation_events, :next_revision,
      :next_event_id, :more_revisions, :more_events, keyword_init: true)

    def read(actor:, room:, after_revision: 0, after_event_id: 0, limit: 50)
      unless valid_integer?(after_revision, 0, MAX_REVISION) &&
          valid_integer?(after_event_id, 0, MAX_EVENT_ID) &&
          valid_integer?(limit, 1, MAX_PAGE)
        raise Errors::InvalidSelection
      end
      with_owner_room(actor, room) do |current|
        policies = owner_policies(actor, current)
        revisions = policies.where("revision > ?", after_revision).order(:revision)
          .limit(limit + 1).pluck(:id, :revision, :mode)
        events = owner_events(actor, current)
          .where("ai_dialogue_simulation_events.id > ?", after_event_id)
          .order("ai_dialogue_simulation_events.id ASC").limit(limit + 1)
          .pluck(*event_columns)
        revision_page = revisions.first(limit)
        event_page = events.first(limit)
        changes = revision_page.filter_map { |row| mode_change(policies, *row) }
        stops = event_page.map { |row| simulation_stop(*row) }
        Page.new(mode_changes: changes.freeze, simulation_events: stops.freeze,
          next_revision: revision_page.last&.fetch(1) || after_revision,
          next_event_id: event_page.last&.first || after_event_id,
          more_revisions: revisions.length > limit, more_events: events.length > limit).freeze
      end
    end

    # The receipt boundary uses the same allowlisted projection and room /
    # membership locks, never caller-supplied kind, owner or event payload.
    # The block is transactional database work only, not external delivery.
    def with_recorded_event(actor:, room:, event_key:)
      unless event_key.instance_of?(String) && event_key.valid_encoding? && event_key.bytesize <= 48
        raise Errors::InvalidSelection
      end
      match = KEY.match(event_key)
      id = match && match[2].to_i
      raise Errors::InvalidSelection unless id && valid_integer?(id, 1, MAX_EVENT_ID)
      with_owner_room(actor, room) do |current|
        if match[1] == "dialogue-policy"
          policies = owner_policies(actor, current)
          row = policies.where(id: id).pick(:id, :revision, :mode)
          entry = row && mode_change(policies, *row)
          source = {ai_dialogue_policy_revision_id: id, ai_dialogue_simulation_event_id: nil}
        else
          row = owner_events(actor, current).where(ai_dialogue_simulation_events: {id: id}).pick(*event_columns)
          entry = row && simulation_stop(*row)
          source = {ai_dialogue_policy_revision_id: nil, ai_dialogue_simulation_event_id: id}
        end
        raise Errors::Unauthorized unless entry
        yield entry, source.freeze
      end
    end

    private

    def with_owner_room(actor, room)
      unless Rails.env.test? && actor.is_a?(User) && actor.persisted? &&
          room.is_a?(Room) && room.persisted?
        raise Errors::Unauthorized
      end
      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message?
        current.with_lock do
          unless current.direct_message? && User.exists?(actor.id) &&
              current.participants.lock.find_by(user_id: actor.id)
            raise Errors::Unauthorized
          end
          yield current
        end
      end
    end

    def owner_policies(actor, room)
      AiDialoguePolicyRevision.where(room_id: room.id, user_id: actor.id)
    end

    def owner_events(actor, room)
      AiDialogueSimulationEvent.joins(ai_dialogue_simulation: :ai_dialogue_policy_revision)
        .where(ai_dialogue_policy_revisions: {room_id: room.id, user_id: actor.id})
        .where.not(ai_dialogue_policy_revisions: {publication_origin: "product_setup"})
        .where(ai_dialogue_simulations: {activation_event_id: nil})
        .where(event: STOP_KINDS.keys)
    end

    def event_columns
      ["ai_dialogue_simulation_events.id", "ai_dialogue_simulation_id",
        "ai_dialogue_policy_revisions.revision", "event", "state", "reason"]
    end

    def mode_change(policies, id, revision, mode)
      previous = revision == 1 ? "off" : policies.where(revision: revision - 1).pick(:mode)
      unless DialoguePolicy::MODES.include?(previous) && DialoguePolicy::MODES.include?(mode)
        raise Errors::InvalidSelection, "Invalid recorded policy history."
      end
      return if previous == mode
      {event_key: "dialogue-policy:#{id}".freeze, kind: :mode_change,
        policy_revision: revision, old_mode: previous.freeze, new_mode: mode.freeze,
        new_consent_required_at_publication: mode != "off",
        origin: :offline, status: :recorded}.freeze
    end

    def simulation_stop(id, run_id, revision, event, state, reason)
      unless STOP_KINDS[event] == state && DialogueConfiguration::REQUIRED_ESCALATIONS.include?(reason)
        raise Errors::InvalidSelection, "Invalid recorded simulation event."
      end
      {event_key: "dialogue-simulation-event:#{id}".freeze,
        kind: event == "escalate" ? :simulation_escalation : :simulation_failure,
        policy_revision: revision, simulation_id: run_id, reason: reason.freeze,
        origin: :offline, status: :recorded}.freeze
    end

    def valid_integer?(value, min, max)
      value.instance_of?(Integer) && value.between?(min, max)
    end
  end
end
