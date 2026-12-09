# frozen_string_literal: true

module AiWorkspace
  # DIA3a: explicit offline intake, not an automatic Message callback.
  # Future after-commit producers must capture the committed event identity
  # and retain it across queue delivery. Never resolve an old event against
  # a newer policy or grant. This service performs no external work.
  class DialogueInboundIntake
    Receipt = Struct.new(:actor_id, :room_id, :source_message_id, :policy_revision,
      :consent_event_id, :script_sha256, :source_version, keyword_init: true)
    Result = Struct.new(:status, :simulation, keyword_init: true)

    def capture(actor:, room:, source_message_id:, expected_revision:, confirmed:)
      invalid! unless confirmed.equal?(true)
      with_room(actor, room) do |current|
        receipt_for!(actor, current, source_message_id, expected_revision)
      end
    end

    # Duplicate delivery returns the existing journal, not a second run.
    # A changed dependency denies even a duplicate; no old run is resumed.
    # The room transaction includes the initial queue-planned transition.
    def accept!(actor:, room:, receipt:)
      invalid! unless receipt.instance_of?(Receipt) &&
        actor.is_a?(User) && actor.id == receipt.actor_id &&
        room.is_a?(Room) && room.id == receipt.room_id
      with_room(actor, room) do |current|
        fresh = receipt_for!(actor, current, receipt.source_message_id, receipt.policy_revision)
        invalid! unless fresh == receipt
        policy = AiDialoguePolicyRevision.find_by!(room: current, user: actor, revision: fresh.policy_revision)
        journal = DialogueSimulationJournal.new
        existing = AiDialogueSimulation.find_by(ai_dialogue_policy_revision: policy,
          source_message_id: fresh.source_message_id)
        if existing
          invalid! unless existing.consent_event_id == fresh.consent_event_id &&
            existing.script_sha256 == fresh.script_sha256 && existing.source_version == fresh.source_version
          next Result.new(status: :duplicate,
            simulation: journal.read(actor: actor, room: current, id: existing.id)).freeze
        end
        run = journal.start!(actor: actor, room: current, source_message_id: fresh.source_message_id,
          expected_revision: fresh.policy_revision, expected_script_sha256: fresh.script_sha256,
          expected_source_version: fresh.source_version)
        run = journal.advance!(actor: actor, room: current, id: run.id,
          expected_revision: fresh.policy_revision, expected_sequence: run.sequence, event: :plan_queue)
        Result.new(status: run.state == :queue_planned ? :accepted : :stopped, simulation: run).freeze
      end
    end

    private

    def receipt_for!(actor, room, source_id, revision)
      invalid! unless source_id.instance_of?(Integer) && source_id.positive? &&
        revision.instance_of?(Integer) && revision.positive?
      decision = DialoguePolicyStore.new.check_current(actor: actor, room: room,
        source_message_id: source_id, expected_revision: revision)
      invalid! unless decision.status == :dry_run_candidate
      policy = AiDialoguePolicyRevision.find_by!(room: room, user: actor, revision: revision)
      consent = policy.ai_dialogue_consent_events.order(id: :desc).first
      source = room.messages.select(:id, :created_at, :updated_at).find_by(id: source_id)
      # Do not retroactively process messages from before explicit opt-in,
      # even if the earlier policy publication would otherwise allow them.
      invalid! unless consent&.granted? && source && source.created_at >= consent.created_at
      script = policy.snapshot.configuration&.script
      invalid! unless script
      Receipt.new(actor_id: actor.id, room_id: room.id, source_message_id: source_id,
        policy_revision: revision, consent_event_id: consent.id, script_sha256: script.sha256,
        source_version: source.updated_at.utc.iso8601(6).freeze).freeze
    end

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

    def invalid!
      raise Errors::InvalidSelection, "Invalid or stale dialogue intake."
    end
  end
end
