# frozen_string_literal: true

module AiWorkspace
  # Existing preview methods remain non-sending. The separate explicit
  # live tick is default OFF and derives its only scope from the server.
  # One canonical committed action per invocation; no scheduler, loop,
  # client IDs, implicit authority or uncertain-transport recovery.
  class DialogueProductWorker
    MAX_STEPS = DialogueOfflineWorker::MAX_STEPS
    LIVE_ENV_KEY = "DIALOGUE_LIVE_PILOT_WORKER"

    # Do not hold a transaction over dispatch, otherwise a marker could
    # escape an uncommitted savepoint. The durable FIFO is the work source:
    # no cursor, speculative recovery or caller-selected run/proposal.
    def run_live_once!(confirmed:)
      raise Errors::Unauthorized unless confirmed.equal?(true) && live_enabled?
      db = ActiveRecord::Base.connection
      raise Errors::InvalidSelection unless db.adapter_name == "PostgreSQL" &&
        !db.transaction_open? && db.select_value("SELECT pg_is_in_recovery()") == false

      scope = DialoguePilotScope.current
      raise Errors::Unauthorized unless scope
      args = ActiveRecord::Base.uncached do
        Room.transaction do
          room = Room.lock.find_by(id: scope.room_id)
          actor = User.find_by(id: scope.owner_id)
          raise Errors::Unauthorized unless room && actor
          current = DialoguePilotScope.authorize!(actor: actor, room: room, role: :owner)
          raise Errors::Unauthorized unless current.fingerprint == scope.fingerprint
          {actor: actor, room: room}
        end
      end
      live_tick!(args, scope)
    end

    def run_batch!(actor:, room:, limit: MAX_STEPS)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?
      unless limit.instance_of?(Integer) && limit.between?(1, MAX_STEPS)
        raise Errors::InvalidSelection, "Invalid product worker batch."
      end
      results = []
      limit.times do
        result = DialogueSimulationJournal.new.tick_product_planning!(actor: actor, room: room)
        break unless result
        results << result
      end
      results.freeze
    end

    # Do not change the planning-only batch contract. The later suggestion
    # lifecycle can invoke this bounded maintenance before observing evidence.
    def retire_stale_checked_batch!(actor:, room:, limit: MAX_STEPS)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?
      unless limit.instance_of?(Integer) && limit.between?(1, MAX_STEPS)
        raise Errors::InvalidSelection, "Invalid product worker batch."
      end
      results = []
      limit.times do
        result = DialogueSimulationJournal.new.retire_next_stale_product_candidate!(actor: actor, room: room)
        break unless result
        results << result
      end
      results.freeze
    end

    private

    def live_enabled?
      Rails.env.production? && ENV[LIVE_ENV_KEY] == "1" &&
        ENV[PostgresUsageLedger::LIVE_INTENT_ENV] == "1" && ENV[DialogueLiveDispatch::ENV_KEY] == "1"
    end

    def recheck_tick!(scope)
      raise Errors::Unauthorized unless live_enabled? &&
        DialoguePilotScope.current&.fingerprint == scope.fingerprint
    end

    def live_tick!(args, scope)
      journal = DialogueSimulationJournal.new
      # Retire an invalid settled FIFO head before delivery observation. This
      # is one durable action; the tick stops here and never skips to newer work.
      terminal = journal.terminalize_obsolete_settled_head!(**args)
      return live_outcome(terminal.fetch(:status)) if terminal.fetch(:status) == :retired

      # A settled head is a delivery/review barrier, not a new claim.
      candidate = journal.observe_next_pilot_settled_candidate!(**args)
      return deliver_live_head!(journal, args, scope, candidate) if candidate

      # Only the reserved phase is eligible for dispatch. Never call the
      # intended-mode observer or recover a previously committed marker.
      prepared = DialogueEvidenceObservation.new.prepare_next_live_request!(**args)
      if prepared
        recheck_tick!(scope)
        result = DialogueLiveDispatch.new.run!(**args, confirmed: true,
          expected_request_hmac: prepared.binding.fetch(:request_hmac))
        return live_outcome(result.fetch(:status), transport_entered: result.fetch(:transport_entered),
          response_observed: result.fetch(:response_observed), receipt_recorded: result.fetch(:receipt_recorded))
      end

      # Claim is a distinct committed action. The next tick reselects the
      # head even after a crash. No new hold when the global admission
      # prerequisites remain unverified (exact wire gates run at dispatch).
      DialogueLiveDispatchAdmission.new.verify_preclaim!.equal?(true) || raise(Errors::InvalidSelection)
      recheck_tick!(scope)
      claim = PostgresUsageLedger.new.claim_next_pilot_attempt!(**args)
      live_outcome(claim.fetch(:status))
    rescue DialogueLiveDispatchAdmission::Blocked
      live_outcome(:admission_blocked)
    rescue Errors::Unauthorized, Errors::InvalidSelection, Errors::ConsentRequired,
        Errors::BudgetExceeded, DialogueLiveSendDecisions::Conflict
      # Expected authority/contention failures stop the tick. Unexpected
      # database/process errors propagate; the next invocation must inspect
      # durable state, never repeat the failed network operation.
      live_outcome(:blocked)
    end

    def deliver_live_head!(journal, args, scope, candidate)
      # These IDs are selected from the current server FIFO, not inputs
      # or credentials. The canonical writer independently locks and
      # revalidates them, including revocation, before committing anything.
      proposal = AiDialogueLiveOwnerProposal.find_by(ai_dialogue_simulation_id: candidate.id,
        room_id: scope.room_id, owner_id: scope.owner_id)
      return live_outcome(:awaiting_resolution) unless proposal
      return live_outcome(:awaiting_owner_review) if proposal.status == "pending"
      return live_outcome(:awaiting_resolution) unless proposal.status == "accepted"
      return live_outcome(:send_disabled) unless ENV[DialogueLiveSendDecisions::ENV_KEY] == "1"

      decisions = AiDialogueLiveSendDecision.where(ai_dialogue_live_owner_proposal_id: proposal.id)
      return live_outcome(:send_revoked) if decisions.where(granted: false).exists?
      decision_id = decisions.where(granted: true, previous_decision_id: nil).pick(:id)
      return live_outcome(:awaiting_send_decision) unless decision_id
      recheck_tick!(scope)
      result = journal.commit_live_reply!(**args, proposal_id: proposal.id,
        expected_decision_id: decision_id, confirmed: true)
      live_outcome(result.fetch(:status))
    end

    def live_outcome(status, transport_entered: false, response_observed: false, receipt_recorded: false)
      {status: status, transport_entered: transport_entered, response_observed: response_observed,
        receipt_recorded: receipt_recorded, paid_authorized: false, send_authorized: false,
        retry_authorized: false, settlement_authorized: false,
        provider_provenance_verified: false, result_access_authorized: false}.freeze
    end
  end
end
