# frozen_string_literal: true

require "json"
require "openssl"

module AiWorkspace
  # DIA3c.3a: an observational, ephemeral evidence inventory for the
  # exact inbound source of a scoped simulation. The existing coverage
  # and context compilers remain authoritative for source access/DLP.
  # Personal stance, source existence and a hash do not prove a fact.
  # No receipt from here can authorize generation, spend, retry or Send.
  class DialogueEvidenceObservation
    VERSION = 1
    Snapshot = Struct.new(:run_id, :policy_revision, :sequence, :source_message_id,
      :personal_stance, :source_truncated, :fingerprint, keyword_init: true) do
      def fact_verified?
        false
      end

      def paid_authorized?
        false
      end

      def send_authorized?
        false
      end
    end

    def observe!(actor:, room:, id:, expected_revision:, expected_sequence:)
      scope = DialogueOfflineScope.current
      unless Rails.env.test? && scope && actor.is_a?(User) && actor.persisted? &&
          room.is_a?(Room) && room.persisted? && actor.id == scope.actor_id &&
          room.id == scope.room_id
        raise Errors::Unauthorized, "Offline evidence scope required."
      end
      unless [id, expected_revision, expected_sequence].all? { |value| value.instance_of?(Integer) && value.positive? }
        invalid!
      end

      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)

        current.with_lock do
          first = capture!(actor, current, scope, id, expected_revision, expected_sequence)
          second = capture!(actor, current, scope, id, expected_revision, expected_sequence)
          invalid! unless first == second
          second
        end
      end
    end

    # Not a signed capability or a bearer token. Rebuild from canonical
    # state; even an equal result has only observational meaning.
    def revalidate!(actor:, room:, snapshot:)
      invalid! unless snapshot.instance_of?(Snapshot)
      fresh = observe!(actor: actor, room: room, id: snapshot.run_id,
        expected_revision: snapshot.policy_revision, expected_sequence: snapshot.sequence)
      invalid! unless fresh == snapshot
      fresh
    end

    # C2-READY-04b.5a: product suggest evidence, not a paid claim.
    # The server selects the oldest checked run; no source/sequence from
    # the caller. Keep the room/dependency locks through both canonical
    # captures. Return the same metadata-only observation, not text.
    def observe_next_product!(actor:, room:)
      observe_product_evidence!(actor: actor, room: room, claimed: false)
    end

    def observe_next_claimed_product!(actor:, room:)
      raise Errors::Unauthorized unless DialogueProductClaimObservation.test_database?
      observe_product_evidence!(actor: actor, room: room, claimed: true)
    end

    def observe_next_intended_product!(actor:, room:)
      raise Errors::Unauthorized unless DialogueProductClaimObservation.test_database?
      observe_product_evidence!(actor: actor, room: room, claimed: true, intent: true)
    end

    private def observe_product_evidence!(actor:, room:, claimed:, intent: false)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?
      unless actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
        raise Errors::Unauthorized
      end

      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)
        current.with_lock do
          journal = DialogueSimulationJournal.new
          select_candidate = lambda do
            if intent
              journal.observe_next_intended_product_candidate!(actor: actor, room: current)
            elsif claimed
              journal.observe_next_claimed_product_candidate!(actor: actor, room: current)
            else
              journal.observe_next_product_candidate!(actor: actor, room: current)
            end
          end
          candidate = select_candidate.call
          next nil unless candidate
          run = AiDialogueSimulation.find_by!(id: candidate.id)
          policy = run.ai_dialogue_policy_revision
          invalid! unless policy.room_id == current.id && policy.user_id == actor.id &&
            policy.product_setup? && run.activation_event_id.present? &&
            policy.revision == candidate.policy_revision
          first = capture_bound!(actor, current, policy, run, candidate.policy_revision, candidate.sequence,
            product_activation: run.activation_event_id)
          second = capture_bound!(actor, current, policy, run, candidate.policy_revision, candidate.sequence,
            product_activation: run.activation_event_id)
          invalid! unless first == second &&
            select_candidate.call == candidate
          if claimed
            hold = AiUsageReservation.find_by(dialogue_simulation_id: run.id)
            exact = intent ? DialogueProductClaimObservation.exact_intent_hold?(hold, actor: actor, room: current,
              policy: policy, run: run) : DialogueProductClaimObservation.exact_hold?(hold, actor: actor, room: current,
              policy: policy, run: run)
            invalid! unless exact && hold.product_evidence_fingerprint == second.fingerprint
          end
          second
        end
      end
    end

    # P1-B1: compile only the canonical claimed inbound source. No caller
    # supplied IDs, wire, evidence, text or permission assertion. Retain
    # room/dependency/ledger locks through both captures and final selection.
    # Return metadata only; the wire is neither persisted nor transmitted.
    def observe_next_live_request!(actor:, room:)
      prepare_next_live_request!(actor: actor, room: room)&.metadata
    end

    # Internal wire reconstruction. In intended mode it is explicitly a
    # read-only verification of a quarantined intent, never a resume API.
    def prepare_next_live_request!(actor:, room:, intent: false)
      raise Errors::Unauthorized unless Rails.env.production? &&
        actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor) &&
            User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          journal = DialogueSimulationJournal.new
          select_candidate = -> {
            if intent
              journal.observe_next_pilot_intended_candidate!(actor: actor, room: current)
            else
              journal.observe_next_pilot_dispatch_candidate!(actor: actor, room: current)
            end
          }
          candidate = select_candidate.call
          next nil unless candidate
          run = AiDialogueSimulation.find_by!(id: candidate.id)
          first = capture_live_request!(actor, current, run, candidate, intent: intent)
          second = capture_live_request!(actor, current, run, candidate, intent: intent)
          invalid! unless first.metadata == second.metadata && first.body == second.body &&
            first.scope == second.scope && first.faq_hmac == second.faq_hmac && select_candidate.call == candidate
          second
        end
      end
    end

    # An old observation cannot authorize a future claim or even a fresh
    # evidence read. Re-select and rebuild; do not accept its IDs as input.
    def revalidate_next_product!(actor:, room:, snapshot:)
      invalid! unless snapshot.instance_of?(Snapshot)
      fresh = observe_next_product!(actor: actor, room: room)
      invalid! unless fresh == snapshot
      fresh
    end

    # Reconstruct the exact evidence that preceded a stored result,
    # not the current checked FIFO head. The journal independently
    # authenticates the stored binding and locks current dependencies.
    # No historical content is returned if policy or evidence changed.
    def revalidate_recorded_product!(actor:, room:, id:)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?
      unless actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
        raise Errors::Unauthorized
      end

      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)
        current.with_lock do
          journal = DialogueSimulationJournal.new
          binding = journal.observe_product_result_binding!(actor: actor, room: current, id: id)
          run = AiDialogueSimulation.find_by!(id: binding.journal.id)
          policy = run.ai_dialogue_policy_revision
          sequence = binding.journal.sequence - 1
          first = capture_bound!(actor, current, policy, run, binding.journal.policy_revision, sequence,
            product_activation: run.activation_event_id)
          second = capture_bound!(actor, current, policy, run, binding.journal.policy_revision, sequence,
            product_activation: run.activation_event_id)
          invalid! unless first == second && first.source_message_id == binding.source_message_id &&
            ActiveSupport::SecurityUtils.secure_compare(first.fingerprint, binding.fingerprint) &&
            journal.observe_product_result_binding!(actor: actor, room: current, id: id) == binding
          second
        end
      end
    end

    private

    def capture!(actor, room, scope, id, revision, sequence)
      policy = DialogueOfflineScope.current_policy(scope, actor, room)
      invalid! unless policy && policy.revision == revision
      journal = DialogueSimulationJournal.new.read(actor: actor, room: room, id: id)
      invalid! unless journal.policy_revision == revision && journal.sequence == sequence &&
        journal.state == :policy_checked
      run = AiDialogueSimulation.find_by(id: id, ai_dialogue_policy_revision_id: policy.id)
      invalid! unless run && run.consent_event_id == scope.consent_event_id

      # No extra reservation is needed for this read-only inspection,
      # including if a synthetic hold already exists.
      decision = DialoguePolicyStore.new.observe_claim_dependencies(actor: actor, room: room,
        source_message_id: run.source_message_id, expected_revision: revision)
      invalid! unless decision.status == :observed
      capture_bound!(actor, room, policy, run, revision, sequence)
    end

    # Shared canonical evidence compiler; both entry points authenticate
    # and rederive journal identity before reaching this private method.
    def capture_bound!(actor, room, policy, run, revision, sequence, product_activation: nil, live_activation: nil)
      source = room.messages.select(:id, :created_at, :updated_at).find_by(id: run.source_message_id)
      invalid! unless source && run.source_version.present? &&
        source.updated_at.utc.iso8601(6) == run.source_version &&
        Time.current - source.created_at < policy.max_duration_seconds

      # The canonical full-history coverage snapshot is bounded and
      # fails closed on capacity/ACL/DLP; the selected compiler reads only
      # the exact inbound source and preserves excerpt/version metadata.
      coverage = ConversationCoverageSnapshotV2.new.build(room: room, actor: actor)
      version = coverage.sources.find { |entry| entry.message_id == source.id }
      invalid! unless version && version.updated_at == run.source_version
      bundle = ReplyContextBuilder.new.build_selected(room: room, actor: actor,
        selected_ids: [source.id])
      row = bundle.rows.sole
      invalid! unless row.message_id == source.id && row.speaker != "you"

      # Only this actor's personal stance, never another participant's
      # private review and never a room-wide approval or verified fact.
      review = AiEvidenceReviewEvent.where(room_id: room.id, message_id: source.id,
        reviewer_id: actor.id).order(id: :desc).first
      stance = if review.nil?
        "not_reviewed"
      elsif review.source_version_sha256 != version.version_sha256
        "stale"
      else
        review.stance
      end

      config = policy.snapshot.configuration
      identity = ["turbo_chat.dialogue_evidence", VERSION, actor.id, room.id,
        policy.id, revision, run.id, sequence, run.consent_event_id, run.script_sha256,
        source.id, run.source_version, version.version_sha256, coverage.source_sha256,
        coverage.consent_sha256, row.source_version, row.source_spans, row.truncated,
        config.instruction_revision, config.instruction_sha256, config.knowledge_receipt,
        review && [review.id, review.source_version_sha256, review.stance]]
      # Preserve existing offline fingerprints. Product evidence has a
      # separate domain and binds the immutable exact activation event.
      identity += ["product_suggest", product_activation] if product_activation
      identity += ["live_pilot", live_activation] if live_activation
      fingerprint = OpenSSL::HMAC.hexdigest("SHA256",
        Rails.application.key_generator.generate_key("ai-dialogue-evidence-observation-v1", 32),
        JSON.generate(identity)).freeze
      snapshot = Snapshot.new(run_id: run.id, policy_revision: revision, sequence: sequence,
        source_message_id: source.id, personal_stance: stance.freeze,
        source_truncated: row.truncated, fingerprint: fingerprint).freeze
      block_given? ? yield(snapshot, row) : snapshot
    end

    def capture_live_request!(actor, room, run, candidate, intent:)
      policy = run.ai_dialogue_policy_revision
      invalid! unless policy.pilot_live? && policy.room_id == room.id && policy.user_id == actor.id &&
        run.activation_event_id.present? && policy.revision == candidate.policy_revision
      grant = DialogueLivePaidGrant.new.observe(actor: actor, room: room)
      hold = AiUsageReservation.lock.find_by(dialogue_simulation_id: run.id)
      identity = {actor: actor, room: room, run: run, grant: grant}
      exact = intent ? DialogueLiveClaimBinding.exact_intent_hold?(hold, **identity) :
        DialogueLiveClaimBinding.exact_hold?(hold, **identity)
      invalid! unless exact && DialogueLiveClaimBinding.source_after_grant?(run: run, grant: grant)
      capture_bound!(actor, room, policy, run, candidate.policy_revision, candidate.sequence,
        live_activation: run.activation_event_id) do |evidence, row|
        invalid! if evidence.source_truncated || %w[disputed withdrawn stale].include?(evidence.personal_stance)
        DialogueLiveRequestBinding.prepare!(row: row, script: policy.snapshot.configuration.script,
          actor: actor, room: room, run: run, sequence: candidate.sequence, hold: hold, evidence: evidence,
          grant: grant, intent: intent)
      end
    end

    def invalid!
      raise Errors::InvalidSelection, "Dialogue evidence unavailable or changed."
    end
  end
end
