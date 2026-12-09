# frozen_string_literal: true

module AiWorkspace
  # DIA2c: persisted OFFLINE journal. Serialize through the same room lock
  # as policy publication and peer consent. Never enqueue, reserve or send.
  # The current dependency checks are observational; later dispatch needs
  # its own atomic authorization and synchronization against all writers.
  class DialogueSimulationJournal
    class Conflict < StandardError; end
    Snapshot = Struct.new(:id, :state, :sequence, :policy_revision,
      :script_sha256, :stop_reason, keyword_init: true)
    STOP_EVENTS = DialogueStateMachine::STOP_EVENTS.keys.freeze

    def start!(actor:, room:, source_message_id:, expected_revision:, expected_script_sha256:,
        expected_source_version: nil)
      with_room(actor, room) do |current|
        require_candidate!(actor, current, source_message_id, expected_revision)
        policy_row = AiDialoguePolicyRevision.find_by!(room: current, user: actor, revision: expected_revision)
        policy = policy_row.snapshot
        script = policy.configuration&.script
        invalid! unless script && script.sha256 == expected_script_sha256
        consent = latest_consent(policy_row)
        source = current.messages.select(:id, :created_at, :updated_at).find_by(id: source_message_id)
        invalid! unless consent&.granted? && source && source.created_at >= consent.created_at
        source_version = source.updated_at.utc.iso8601(6)
        invalid! unless expected_source_version.nil? || expected_source_version == source_version
        if AiDialogueSimulation.exists?(ai_dialogue_policy_revision: policy_row, source_message_id: source_message_id)
          raise Conflict, "Simulation already recorded."
        end
        run = AiDialogueSimulation.create!(ai_dialogue_policy_revision: policy_row,
          source_message_id: source_message_id, consent_event_id: consent.id,
          machine_version: DialogueStateMachine::VERSION, script_sha256: script.sha256,
          source_version: source_version)
        machine = DialogueStateMachine.start(policy: policy, source_message_id: source_message_id)
        snapshot(run, append!(run, machine, :eligibility_passed))
      end
    rescue ActiveRecord::RecordNotUnique
      raise Conflict, "Simulation already recorded."
    end

    def read(actor:, room:, id:)
      with_room(actor, room) do |current|
        run = owned!(actor, current, id)
        snapshot(run, replay!(run))
      end
    end

    def advance!(actor:, room:, id:, expected_revision:, expected_sequence:,
        event:, reason: nil, facts: nil)
      with_room(actor, room) do |current|
        run = owned!(actor, current, id)
        machine = replay!(run)
        unless expected_revision.eql?(machine.policy_revision) && expected_sequence.eql?(machine.sequence)
          raise Conflict, "Stale dialogue simulation."
        end
        invalid! if machine.terminal?
        if STOP_EVENTS.include?(event)
          invalid! unless facts.nil?
          next snapshot(run, append!(run, machine, event, reason: reason))
        end
        invalid! unless reason.nil? && event != :eligibility_passed
        # A revoke/regrant changes consent identity even if the policy did
        # not change. Never revive the already recorded simulation.
        decision = DialoguePolicyStore.new.check_current(actor: actor, room: current,
          source_message_id: run.source_message_id, expected_revision: expected_revision)
        consent = latest_consent(run.ai_dialogue_policy_revision)
        source = current.messages.where(id: run.source_message_id).pick(:updated_at)
        source_current = run.source_version.present? && source &&
          source.utc.iso8601(6) == run.source_version
        unless decision.status == :dry_run_candidate && consent&.granted? &&
            consent.id == run.consent_event_id && source_current
          stop = %i[event_expired spend_limit_reached turn_limit_reached cooldown_active outstanding_usage].include?(decision.reason) ?
            "limit_exhausted" : "permission_changed"
          next snapshot(run, append!(run, machine, :fail, reason: stop))
        end
        if event == :simulate_validation
          invalid! unless machine.state == :validation_pending
          outcome = run.ai_dialogue_policy_revision.snapshot.configuration.script.evaluate(facts: facts)
          unless outcome.status == :goal_met
            # Unknown facts cannot become proof. A new reviewed simulation
            # is needed; the journal intentionally stores no fact values.
            escalation = outcome.reason.to_s
            escalation = "missing_required_fact" unless DialogueConfiguration::REQUIRED_ESCALATIONS.include?(escalation)
            next snapshot(run, append!(run, machine, :escalate, reason: escalation))
          end
        else
          invalid! unless facts.nil?
        end
        snapshot(run, append!(run, machine, event))
      end
    end

    private

    def with_room(actor, room)
      unless actor.is_a?(User) && actor.persisted? && User.exists?(actor.id) &&
          room.is_a?(Room) && room.persisted?
        raise Errors::Unauthorized
      end
      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)
        current.with_lock do
          raise Errors::Unauthorized unless current.direct_message? && current.accessible_to?(actor)
          yield current
        end
      end
    end

    def require_candidate!(actor, room, source, revision)
      decision = DialoguePolicyStore.new.check_current(actor: actor, room: room,
        source_message_id: source, expected_revision: revision)
      invalid! unless decision.status == :dry_run_candidate
    end

    def owned!(actor, room, id)
      invalid! unless id.instance_of?(Integer) && id.positive?
      AiDialogueSimulation.joins(:ai_dialogue_policy_revision)
        .where(ai_dialogue_policy_revisions: {room_id: room.id, user_id: actor.id})
        .find_by(id: id) || raise(Errors::Unauthorized)
    end

    def latest_consent(policy_row)
      policy_row.ai_dialogue_consent_events.order(id: :desc).first
    end

    def replay!(run)
      policy = run.ai_dialogue_policy_revision.snapshot
      invalid! unless run.machine_version == DialogueStateMachine::VERSION &&
        policy.configuration&.script&.sha256 == run.script_sha256
      machine = DialogueStateMachine.start(policy: policy, source_message_id: run.source_message_id)
      events = run.ai_dialogue_simulation_events.order(:sequence).limit(9).to_a
      invalid! if events.empty? || events.size > 8
      events.each do |row|
        # Use only existing allowlisted symbols, not arbitrary interned input.
        allowed = DialogueStateMachine::TRANSITIONS.values.flat_map(&:keys) + STOP_EVENTS
        event = allowed.find { |value| value.to_s == row.event }
        invalid! unless event && row.sequence == machine.sequence + 1
        machine = machine.transition(event: event, expected_sequence: machine.sequence,
          expected_policy_revision: machine.policy_revision, reason: row.reason)
        invalid! unless machine.state.to_s == row.state
      end
      machine
    end

    def append!(run, machine, event, reason: nil)
      next_machine = machine.transition(event: event, expected_sequence: machine.sequence,
        expected_policy_revision: machine.policy_revision, reason: reason)
      AiDialogueSimulationEvent.create!(ai_dialogue_simulation: run, sequence: next_machine.sequence,
        event: event.to_s, state: next_machine.state.to_s, reason: next_machine.stop_reason)
      next_machine
    end

    def snapshot(run, machine)
      Snapshot.new(id: run.id, state: machine.state, sequence: machine.sequence,
        policy_revision: machine.policy_revision, script_sha256: run.script_sha256.dup.freeze,
        stop_reason: machine.stop_reason).freeze
    end

    def invalid!
      raise Errors::InvalidSelection, "Invalid dialogue simulation."
    end
  end
end
