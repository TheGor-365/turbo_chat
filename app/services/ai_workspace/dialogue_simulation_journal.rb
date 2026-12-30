# frozen_string_literal: true

require "json"
require "openssl"

module AiWorkspace
  # Canonical persisted dialogue journal. Serialize through the same room
  # lock as publication and peer consent. Offline and preview entry points
  # remain non-sending; the explicit live writer below is a distinct atomic
  # boundary and consumes only a separately recorded owner Send decision.
  class DialogueSimulationJournal
    class Conflict < StandardError; end
    Snapshot = Struct.new(:id, :state, :sequence, :policy_revision,
      :script_sha256, :stop_reason, keyword_init: true)
    STOP_EVENTS = DialogueStateMachine::STOP_EVENTS.keys.freeze
    # Checked-head maintenance may terminate only a known invalidation
    # of the immutable source/authority. Temporary limits, unavailable
    # observations and unknown reasons must leave the work pending.
    PRODUCT_CHECKED_PERMISSION_STOPS = %i[permission_changed permission_required membership_required
      scope_mismatch stale_policy stale_activation activation_consent_changed owner_paused
      owner_activation_required product_setup_required product_preset_required policy_off
      policy_dependencies_changed configuration_dependencies_changed configuration_required
      script_required automation_consent_required invalid_event not_human_inbound
      peer_not_allowed unsupported_room event_outside_policy event_before_consent
      event_before_activation goal_changed].freeze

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

    # Product intake uses the SAME immutable journal and transition machine.
    # Only the initial eligible/queue_planned entries are permitted here.
    # The preview source producer may invoke it; no browser route,
    # provider or transport call site. Product planning is a separate
    # bounded entry point below, never the offline read/advance API.
    # Caller IDs are optimistic identity checks, never authorization.
    ProductIntakeResult = Struct.new(:status, :simulation, :activation_event_id, keyword_init: true) do
      def runtime_status = :unavailable
      def paid_authorized? = false
      def send_authorized? = false
    end

    def accept_product_inbound!(**attributes)
      raise Errors::InvalidSelection if attributes.key?(:live)
      accept_product_inbound_for!(**attributes, live: false)
    end

    # Production authority is rederived by the policy store under the same
    # canonical room/dependency locks; no synthetic result or provider call.
    def accept_pilot_inbound!(**attributes)
      raise Errors::InvalidSelection if attributes.key?(:live)
      accept_product_inbound_for!(**attributes, live: true)
    end

    private def accept_product_inbound_for!(actor:, room:, source_message_id:, expected_revision:,
        expected_activation_event_id:, expected_consent_event_id:, expected_source_version:, live:)
      raise Errors::Unauthorized unless (live ? Rails.env.production? : (Rails.env.test? || Rails.env.development?))
      invalid! unless [source_message_id, expected_revision, expected_activation_event_id,
        expected_consent_event_id].all? { |id| id.instance_of?(Integer) && id.positive? } &&
        expected_source_version.instance_of?(String) && expected_source_version.bytesize == 27

      # An explicit savepoint guarantees no partially appended queue even
      # if a caller rescues a failure inside its surrounding transaction.
      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          row = AiDialoguePolicyRevision.where(room: current, user: actor).order(revision: :desc).first
          invalid! unless row&.product_setup? && row.revision == expected_revision && row.pilot_live? == live &&
            row.mode == (live ? "auto_limited" : "suggest")
          config = row.snapshot.configuration
          invalid! unless config&.script
          lock_product_intake_dependencies!(actor, current, config, source_message_id)
          store = DialoguePolicyStore.new
          revalidate = lambda do
            observer = live ? :observe_pilot_armed_inbound : :observe_armed_product_inbound
            result = store.public_send(observer, actor: actor, room: current,
              source_message_id: source_message_id, expected_revision: expected_revision,
              expected_activation_event_id: expected_activation_event_id)
            invalid! unless result.status == :event_observed &&
              result.revision == expected_revision && result.source_message_id == source_message_id &&
              result.activation_event_id == expected_activation_event_id &&
              result.consent_event_id == expected_consent_event_id &&
              result.source_version == expected_source_version
          end
          revalidate.call

          existing = AiDialogueSimulation.find_by(ai_dialogue_policy_revision: row, source_message_id: source_message_id)
          if existing
            invalid! unless existing.activation_event_id == expected_activation_event_id &&
              existing.consent_event_id == expected_consent_event_id &&
              existing.source_version == expected_source_version && existing.script_sha256 == config.script.sha256
            next ProductIntakeResult.new(status: :duplicate, simulation: snapshot(existing, replay!(existing)),
              activation_event_id: existing.activation_event_id).freeze
          end

          # A live event may not be republished as another run even if a
          # policy/activation is superseded at the same timestamp.
          if live
            invalid! if AiDialogueSimulation.joins(:ai_dialogue_policy_revision)
              .where(ai_dialogue_policy_revisions: {room_id: current.id, user_id: actor.id})
              .exists?(source_message_id: source_message_id)
          end
          run = AiDialogueSimulation.create!(ai_dialogue_policy_revision: row,
            source_message_id: source_message_id, consent_event_id: expected_consent_event_id,
            activation_event_id: expected_activation_event_id, machine_version: DialogueStateMachine::VERSION,
            script_sha256: config.script.sha256, source_version: expected_source_version)
          machine = DialogueStateMachine.start(policy: row.snapshot, source_message_id: source_message_id)
          machine = append!(run, machine, :eligibility_passed)
          machine = append!(run, machine, :plan_queue)
          # The room lock serializes policy/activation/consent publication.
          # Recheck dependencies before commit; the later claim/dispatch
          # still requires independent transactional authority.
          revalidate.call
          ProductIntakeResult.new(status: :accepted, simulation: snapshot(run, machine),
            activation_event_id: run.activation_event_id).freeze
        end
      end
    rescue ActiveRecord::RecordNotUnique
      raise Conflict, "Dialogue intake already recorded."
    end

    # C2-READY-04b.4a: one committed, DB-only product planning step.
    # Keep the same journal/state machine and room lock. A caller cannot
    # choose an event, source ID, policy revision or activation identity.
    # No context compilation, claim/hold, provider, result or Send.
    def tick_product_planning!(actor:, room:)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?

      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          pending = AiDialogueSimulationEvent.joins(ai_dialogue_simulation: :ai_dialogue_policy_revision)
            .where(ai_dialogue_policy_revisions: {room_id: current.id, user_id: actor.id, publication_origin: "product_setup", mode: "suggest"})
            .where.not(ai_dialogue_simulations: {activation_event_id: nil})
            .where(state: DialogueOfflinePoller::NEXT_EVENTS.keys)
            .where(DialogueOfflinePoller::LATEST_ONLY)
          # Same bounded trailing debounce as offline planning. Select
          # committed runs, not client input or a process-local cursor.
          newest = pending.maximum("ai_dialogue_simulations.created_at")
          next nil if newest.nil? || Time.current - newest < 2.seconds
          last = pending.order(:ai_dialogue_simulation_id).first
          next nil unless last

          run = last.ai_dialogue_simulation
          machine = replay!(run)
          invalid! unless machine.sequence == last.sequence && machine.state.to_s == last.state
          row = run.ai_dialogue_policy_revision
          config = row.snapshot.configuration
          invalid! unless row.mode == "suggest" && config&.product_goal_source == DialogueConfiguration::SHARED_GOAL
          # Missing/deleted dependencies may terminate this historical
          # run, but a database error is not permission to advance it.
          reason = product_planning_block(run, row, config, actor, current)
          if reason
            # Transient accounting/database availability does not authorize
            # a transition or permanently consume a valid queued source.
            next nil if reason == :usage_unavailable || reason == :configuration_unavailable
            stop = %i[event_expired spend_limit_reached turn_limit_reached cooldown_active outstanding_usage shared_budget_unavailable outside_working_hours].include?(reason) ?
              "limit_exhausted" : "permission_changed"
            next snapshot(run, append!(run, machine, :fail, reason: stop))
          end

          advanced = append!(run, machine, DialogueOfflinePoller::NEXT_EVENTS.fetch(last.state))
          # Keep writer locks through commit; if a second check fails,
          # roll back this transition instead of publishing stale progress.
          invalid! if product_planning_block(run, row, config, actor, current)
          snapshot(run, advanced)
        end
      end
    end

    # P1-A2b: FIFO metadata preparation. The ledger owns the enclosing
    # transaction and is the only writer of a live accounting reservation.
    # This method cannot select a client-supplied source or grant.
    def prepare_next_pilot_claim!(actor:, room:)
      raise Errors::Unauthorized unless Rails.env.production?
      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          invalid! unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          candidate = pilot_claim_head(actor, current)
          next pilot_claim_result(:empty) unless candidate
          run, machine, row, config = candidate
          # Never replace or refund a surviving allocation, including after
          # crash, pause, expiry, or a new policy revision.
          if machine.state == :generation_planned
            reason = pilot_claim_block(run, row, config, actor, current, claimed: true)
            next pilot_claim_result(reason ? :blocked : :already_claimed)
          end
          next pilot_claim_result(:waiting) if Time.current - run.created_at < 2.seconds
          reason = pilot_claim_block(run, row, config, actor, current)
          if reason
            if PRODUCT_CHECKED_PERMISSION_STOPS.include?(reason) ||
                %i[pilot_scope_changed event_expired human_takeover source_changed].include?(reason)
              stop = reason == :event_expired ? "limit_exhausted" : "permission_changed"
              append!(run, machine, :fail, reason: stop)
              next pilot_claim_result(:retired)
            end
            # Temporary capacity, availability and unknown failures leave
            # the FIFO head in place. Never skip it to spend on a newer run.
            next pilot_claim_result(:blocked)
          end
          grant = DialogueLivePaidGrant.new.observe(actor: actor, room: current)
          if %i[expired revoked period_unavailable].include?(grant[:status])
            append!(run, machine, :fail, reason: "permission_changed")
            next pilot_claim_result(:retired)
          end
          next pilot_claim_result(:blocked) unless DialogueLiveClaimBinding.fingerprint(run: run, grant: grant)
          unless DialogueLiveClaimBinding.source_after_grant?(run: run, grant: grant)
            append!(run, machine, :fail, reason: "permission_changed")
            next pilot_claim_result(:retired)
          end
          pilot_claim_result(:ready, run_id: run.id, grant_event_id: grant[:event_id],
            grant_fingerprint: grant[:fingerprint])
        end
      end
    end

    # Complete only with the exact already-persisted live hold, rechecking
    # the same FIFO head and authority. No callback/receipt supplied by an
    # external caller can advance a run. Only planned states are appended,
    # NOT context compilation, generation, billing or Send evidence.
    def complete_next_pilot_claim!(actor:, room:, run_id:)
      raise Errors::Unauthorized unless Rails.env.production?
      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          invalid! unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          candidate = pilot_claim_head(actor, current)
          invalid! unless candidate
          run, machine, row, config = candidate
          invalid! unless run.id == run_id && %i[queue_planned context_planned policy_checked].include?(machine.state)
          invalid! if pilot_claim_block(run, row, config, actor, current, claimed: true)
          while (transition = DialogueOfflinePoller::NEXT_EVENTS[machine.state.to_s])
            machine = append!(run, machine, transition)
          end
          invalid! unless machine.state == :policy_checked
          machine = append!(run, machine, :plan_generation)
          invalid! if pilot_claim_block(run, row, config, actor, current, claimed: true)
          pilot_claim_result(:claimed, run_id: run.id)
        end
      end
    end

    # Production dispatch preparation: exact server FIFO head only, without
    # moving the journal or treating a planned state as a provider receipt.
    # The canonical claim guard takes dependency locks before accounting.
    def observe_next_pilot_dispatch_candidate!(actor:, room:)
      observe_pilot_dispatch_candidate_for!(actor: actor, room: room, intent: false)
    end

    def observe_next_pilot_intended_candidate!(actor:, room:)
      observe_pilot_dispatch_candidate_for!(actor: actor, room: room, intent: true)
    end

    # Only the existing FIFO head may progress to delivery review. A
    # settled allocation is not a dispatch intent or a simulated result.
    def observe_next_pilot_settled_candidate!(actor:, room:)
      raise Errors::Unauthorized unless Rails.env.production?
      return nil unless ENV[DialogueLiveDispatch::ENV_KEY] == "1" &&
        ENV[PostgresUsageLedger::LIVE_INTENT_ENV] == "1"
      observe_pilot_dispatch_candidate_for!(actor: actor, room: room, intent: false, settled: true)
    end

    private def observe_pilot_dispatch_candidate_for!(actor:, room:, intent:, settled: false)
      raise Errors::Unauthorized unless Rails.env.production?
      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          invalid! unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          candidate = pilot_claim_head(actor, current)
          next nil unless candidate
          run, machine, row, config = candidate
          next nil unless machine.state == :generation_planned
          next nil if pilot_claim_block(run, row, config, actor, current, claimed: true, intent: intent, settled: settled)
          snapshot(run, machine)
        end
      end
    end

    # An explicit owner rejection is terminal for this exact settled FIFO head.
    # Escalation records human takeover; it never sends, refunds, retries or
    # changes the already-settled usage allocation. The journal event and the
    # proposal decision share the caller's transaction.
    def terminalize_rejected_live_proposal!(actor:, room:, proposal_id:)
      raise Errors::Unauthorized unless Rails.env.production?
      raise Errors::InvalidSelection unless proposal_id.instance_of?(Integer) &&
        proposal_id.between?(1, DialoguePaidRequestBinding::MAX_ID)

      with_room(actor, room) do |current|
        DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
        invalid! unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
        proposal = AiDialogueLiveOwnerProposal.where(room_id: current.id, owner_id: actor.id)
          .lock.find_by(id: proposal_id)
        invalid! unless proposal&.status == "rejected"

        candidate = pilot_claim_head(actor, current)
        invalid! unless candidate
        run, machine, = candidate
        invalid! unless run.id == proposal.ai_dialogue_simulation_id &&
          machine.state == :generation_planned

        terminal = append!(run, machine, :escalate, reason: "human_takeover")
        pilot_claim_result(:escalated, run_id: run.id, sequence: terminal.sequence)
      end
    end

    # Close is an explicit restrictive owner decision, distinct from awareness.
    # The canonical terminal journal event is the durable closure record; do
    # not overwrite handoff acknowledgement timestamps or add a second state
    # machine. Only the exact settled FIFO head may be closed.
    def close_live_operator_handoff!(actor:, room:, handoff_id:, expected_status:, confirmed:)
      raise Errors::Unauthorized unless Rails.env.production? && confirmed.equal?(true)
      invalid! unless handoff_id.instance_of?(Integer) &&
        handoff_id.between?(1, DialoguePaidRequestBinding::MAX_ID) &&
        %w[pending acknowledged].include?(expected_status)

      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          invalid! unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          handoff = AiDialogueLiveOperatorHandoff.where(room_id: current.id, owner_id: actor.id)
            .lock.find_by(id: handoff_id)
          invalid! unless handoff
          raise Conflict if handoff.status != expected_status || closed_live_operator_handoff_at(handoff, scope: scope)

          candidate = pilot_claim_head(actor, current)
          invalid! unless candidate
          run, machine, policy, = candidate
          invalid! unless run.id == handoff.ai_dialogue_simulation_id &&
            machine.state == :generation_planned && machine.sequence == 5 &&
            run.source_message_id == handoff.source_message_id &&
            policy.id == handoff.ai_dialogue_policy_revision_id && policy.revision == handoff.policy_revision &&
            policy.peer_id == scope.customer_id &&
            !AiDialogueLiveOwnerProposal.exists?(ai_dialogue_simulation_id: run.id) &&
            terminalizable_settled_hold?(run, current, actor, handoff: handoff)

          append!(run, machine, :escalate, reason: "human_takeover")
          closed_at = closed_live_operator_handoff_at(handoff, scope: scope)
          invalid! unless closed_at
          [handoff, closed_at].freeze
        end
      end
    end

    # Internal read projection, invoked only under the canonical room/owner
    # locks by the scoped handoff inbox or the writer above. An exact native
    # live handoff has a unique run; sequence 6 human takeover with no FAQ
    # proposal is its explicit close event, not an acknowledgement or a
    # permission-change failure. Replay the history before projecting it.
    def closed_live_operator_handoff_at(handoff, scope:)
      event = AiDialogueSimulationEvent.find_by(ai_dialogue_simulation_id: handoff.ai_dialogue_simulation_id,
        sequence: 6, event: "escalate", state: "escalated", reason: "human_takeover")
      return nil unless event

      run = handoff.ai_dialogue_simulation
      policy = run.ai_dialogue_policy_revision
      invalid! unless scope.room_id == handoff.room_id && scope.owner_id == handoff.owner_id &&
        policy.peer_id == scope.customer_id && policy.pilot_live? && policy.room_id == handoff.room_id &&
        policy.user_id == handoff.owner_id && policy.id == handoff.ai_dialogue_policy_revision_id &&
        policy.revision == handoff.policy_revision && run.source_message_id == handoff.source_message_id &&
        run.activation_event_id.present? && event.created_at >= handoff.created_at &&
        !AiDialogueLiveOwnerProposal.exists?(ai_dialogue_simulation_id: run.id)
      machine = replay!(run)
      invalid! unless machine.sequence == event.sequence && machine.state == :escalated &&
        machine.stop_reason == "human_takeover"
      event.created_at
    end

    # Retire only the exact current settled FIFO head when durable native
    # settlement evidence exists and its authority/dependencies are no longer
    # valid. Unknown, transient or accounting-integrity failures remain blocked.
    def terminalize_obsolete_settled_head!(actor:, room:)
      raise Errors::Unauthorized unless Rails.env.production?
      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          invalid! unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          candidate = pilot_claim_head(actor, current)
          next pilot_claim_result(:empty) unless candidate
          run, machine, row, config = candidate
          next pilot_claim_result(:blocked, run_id: run.id) unless machine.state == :generation_planned
          next pilot_claim_result(:blocked, run_id: run.id) unless terminalizable_settled_hold?(run, current, actor)

          grant = DialogueLivePaidGrant.new.observe(actor: actor, room: current)
          stop_reason = if %i[revoked expired stale not_recorded profile_unavailable period_unavailable].include?(grant[:status])
            "permission_changed"
          elsif grant[:status] == :current
            reason = pilot_claim_block(run, row, config, actor, current, claimed: true, settled: true)
            terminal_stop_reason(reason)
          end
          next pilot_claim_result(:blocked, run_id: run.id) unless stop_reason

          terminal = append!(run, machine, :fail, reason: stop_reason)
          stale_live_head_dependents!(run)
          pilot_claim_result(:retired, run_id: run.id, sequence: terminal.sequence, reason: stop_reason)
        end
      end
    end

    # P1-B4b.2 — one exact accepted, settled FIFO proposal. Do not invoke
    # inside a caller's transaction: a savepoint is not a committed reply.
    # All authority is re-derived before the first INSERT under the same
    # room/dependency/ledger locks. Message, terminal event and owner receipt
    # commit together. A repeated exact call only reads historical evidence.
    # No worker/route, provider call, new spend or transport replay.
    def commit_live_reply!(actor:, room:, proposal_id:, expected_decision_id:, confirmed:)
      raise Errors::Unauthorized unless confirmed.equal?(true)
      require_live_reply_boundary!
      with_live_reply_room(actor, room, proposal_id, expected_decision_id) do |current, scope, proposal|
        prior = live_reply_event(proposal)
        next live_reply_snapshot!(proposal, prior, expected_decision_id, status: :already_committed) if prior

        live_reply_enabled!
        observation = DialogueLiveSendDecisions.new.observe!(actor: actor, room: current,
          proposal_id: proposal.id, expected_decision_id: expected_decision_id)
        invalid! unless observation[:status] == :current && observation[:decision_id] == expected_decision_id
        candidate = pilot_claim_head(actor, current)
        invalid! unless candidate
        run, machine, row, config = candidate
        invalid! unless run.id == proposal.ai_dialogue_simulation_id &&
          machine.state == :generation_planned && proposal.status == "accepted" &&
          proposal.owner_id == actor.id && proposal.room_id == current.id &&
          proposal.source_message_id == run.source_message_id &&
          row.pilot_live? && config.pilot_scope_fingerprint == scope.fingerprint

        decision = AiDialogueLiveSendDecision.lock.find_by(id: expected_decision_id,
          ai_dialogue_live_owner_proposal_id: proposal.id, granted: true)
        invalid! unless decision && decision.previous_decision_id.nil?
        source = current.messages.lock.find_by(id: run.source_message_id, user_id: scope.customer_id)
        invalid! unless source && source.updated_at.utc.iso8601(6) == run.source_version
        hold = AiUsageReservation.lock.find(proposal.ai_usage_reservation_id)
        # The preparation chose and revalidated the exact owner-authored
        # FAQ text. No provider text or caller body participates in Send.
        live_reply_enabled!
        message = current.messages.create!(user: actor, reply_to: source,
          body: proposal.candidate_body, ai_assisted: true, origin: "ai_generated")
        next_machine = machine.transition(event: DialogueStateMachine::LIVE_REPLY_EVENT,
          expected_sequence: machine.sequence, expected_policy_revision: machine.policy_revision)
        event = AiDialogueSimulationEvent.create!(ai_dialogue_simulation: run,
          sequence: next_machine.sequence, state: next_machine.state.to_s,
          event: DialogueStateMachine::LIVE_REPLY_EVENT.to_s,
          live_send_decision_id: decision.id, live_reply_message_id: message.id,
          live_reply_hmac: live_reply_signature(run, proposal, decision, message.id, next_machine.sequence))
        AiDialogueOwnerReceipt.create!(ai_dialogue_simulation_event: event)

        # Rechecking full inbound eligibility now would treat our own new
        # message as takeover. The original dependency locks remain held;
        # independently recheck switches, scope and grant/profile expiry
        # immediately before commit without reopening or replaying a run.
        live_reply_enabled!
        latest_scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
        grant = DialogueLivePaidGrant.new.observe(actor: actor, room: current)
        invalid! unless latest_scope.fingerprint == scope.fingerprint && grant[:status] == :current &&
          DialogueLiveClaimBinding.exact_settled_hold?(hold, actor: actor, room: current, run: run, grant: grant)
        result = live_reply_snapshot!(proposal, event, expected_decision_id, status: :committed)
        live_reply_enabled!
        result
      end
    end

    # Explicit GET-like recovery for an unknown result, even after Send
    # switch/paid authority expires. Current owner/DM scope remains required.
    # Absence is never permission to retry a provider or Send operation.
    def read_live_reply_commit!(actor:, room:, proposal_id:, expected_decision_id:)
      require_live_reply_boundary!
      with_live_reply_room(actor, room, proposal_id, expected_decision_id) do |_current, _scope, proposal|
        event = live_reply_event(proposal)
        if event
          live_reply_snapshot!(proposal, event, expected_decision_id, status: :committed)
        else
          invalid! unless AiDialogueLiveSendDecision.exists?(id: expected_decision_id,
            ai_dialogue_live_owner_proposal_id: proposal.id, granted: true)
          {status: :not_committed, paid_authorized: false, send_authorized: false, retry_authorized: false}.freeze
        end
      end
    end

    # The original terminal event is the only live inbox source. Ordinary
    # ai_generated messages, offline receipts and handoffs do not qualify.
    # Read and acknowledge only under the current exact owner/DM scope;
    # changing Send/paid authorization does not erase committed history.
    def list_live_reply_receipts!(actor:, room:, after_event_id:, limit:)
      invalid! unless after_event_id.instance_of?(Integer) &&
        after_event_id.between?(0, DialoguePaidRequestBinding::MAX_ID) &&
        limit.instance_of?(Integer) && limit.between?(1, 20)
      with_live_receipt_room(actor, room) do |current, scope|
        rows = live_receipt_events(current, scope)
          .where("ai_dialogue_simulation_events.id > ?", after_event_id)
          .order("ai_dialogue_simulation_events.id ASC").limit(limit + 1).to_a
        entries = rows.first(limit).map { |event| live_owner_receipt_snapshot!(event) }.freeze
        {entries: entries, next_event_id: entries.last&.fetch(:event_id) || after_event_id,
          more_events: rows.size > limit, origin: :live_committed,
          paid_authorized: false, send_authorized: false, retry_authorized: false}.freeze
      end
    end

    def acknowledge_live_reply_receipt!(actor:, room:, event_id:, expected_status:, confirmed:)
      raise Errors::Unauthorized unless confirmed.equal?(true)
      invalid! unless event_id.instance_of?(Integer) &&
        event_id.between?(1, DialoguePaidRequestBinding::MAX_ID) && expected_status == "pending"
      with_live_receipt_room(actor, room) do |current, scope|
        event = live_receipt_events(current, scope).find_by(id: event_id)
        invalid! unless event
        before = live_owner_receipt_snapshot!(event)
        receipt = AiDialogueOwnerReceipt.lock.find(before.fetch(:receipt_id))
        raise Conflict unless receipt.acknowledged_at.nil?
        latest = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
        invalid! unless latest.fingerprint == scope.fingerprint
        receipt.update!(acknowledged_at: Time.current)
        live_owner_receipt_snapshot!(event)
      end
    end

    # Product suggest is not an automatic accounting attempt. Select
    # the oldest checked product run on the server, rederive its authority
    # under the same locks, and return metadata only. A stale head is
    # deliberately not skipped or mutated by this read-only observer.
    def observe_next_product_candidate!(actor:, room:)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?

      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          candidate = checked_product_head(actor, current)
          next nil unless candidate

          run, machine, row, config = candidate
          invalid! if product_planning_block(run, row, config, actor, current)
          snapshot(run, machine)
        end
      end
    end

    # Separate claimed candidate, keeping the normal FIFO and writer locks.
    def observe_next_claimed_product_candidate!(actor:, room:)
      observe_next_attributed_product_candidate!(actor: actor, room: room, intent: false)
    end

    def observe_next_intended_product_candidate!(actor:, room:)
      observe_next_attributed_product_candidate!(actor: actor, room: room, intent: true)
    end

    private def observe_next_attributed_product_candidate!(actor:, room:, intent:)
      raise Errors::Unauthorized unless DialogueProductClaimObservation.test_database?
      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          invalid! unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          invalid! if pending_product_results(actor, current).exists?
          candidate = checked_product_head(actor, current)
          next nil unless candidate
          run, machine, row, config = candidate
          invalid! if product_planning_block(run, row, config, actor, current, claimed: true, intent: intent)
          snapshot(run, machine)
        end
      end
    end

    # Explicit bounded maintenance, separate from evidence observation.
    # Only the oldest checked product run can be retired. A healthy or
    # temporarily blocked head stays in place; no skip, resume or result.
    # Caller supplies neither reason nor journal identity.
    def retire_next_stale_product_candidate!(actor:, room:)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?

      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          candidate = checked_product_head(actor, current)
          next nil unless candidate

          run, machine, row, config = candidate
          reason = product_planning_block(run, row, config, actor, current)
          stop = if reason == :event_expired
            "limit_exhausted"
          elsif PRODUCT_CHECKED_PERMISSION_STOPS.include?(reason)
            "permission_changed"
          end
          next nil unless stop

          # Reuse the immutable journal and terminal state. No charge,
          # receipt, provider call or Send is authorized by a stop.
          snapshot(run, append!(run, machine, :fail, reason: stop))
        end
      end
    end

    # C2-READY-04b.5b.2b.1: explicitly authorized preview result.
    # A result is a single immutable event, with its exact pre-transition
    # evidence fingerprint. No raw model body, facts, receipt or Send.
    # Caller cannot pick a run or a stop reason. An unresolved suggestion
    # blocks further results in this owner/room stream; resolution and
    # guarded result access are deliberately separate later contracts.
    def record_next_product_result!(actor:, room:, evidence:, body:, confirmed:)
      raise Errors::Unauthorized unless (Rails.env.test? || Rails.env.development?) && confirmed == true
      invalid! unless evidence.instance_of?(DialogueEvidenceObservation::Snapshot)

      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          invalid! if pending_product_results(actor, current).exists?
          candidate = checked_product_head(actor, current)
          invalid! unless candidate
          run, machine, row, config = candidate
          invalid! unless evidence.run_id == run.id && evidence.sequence == machine.sequence &&
            evidence.policy_revision == row.revision && evidence.source_message_id == run.source_message_id
          invalid! if product_planning_block(run, row, config, actor, current)

          # Revalidate the raw untrusted result inside this same transaction
          # and lock scope. Never accept a precomputed Result or fact map.
          result = DialogueStructuredOutput.new.validate_next_product!(actor: actor, room: current,
            evidence: evidence, body: body)
          invalid! unless %i[ask_planned handoff].include?(result.status)
          event = result.status == :ask_planned ? :plan_suggestion : :escalate
          reason = event == :escalate ? result.reason.to_s : nil
          advanced = append!(run, machine, event, reason: reason,
            product_evidence_fingerprint: evidence.fingerprint)
          # The checked state has been consumed; recheck authority, not a
          # new FIFO candidate. Roll back the append if authority changed.
          invalid! if product_planning_block(run, row, config, actor, current)
          snapshot(run, advanced)
        end
      end
    end

    # C2-READY-04b.5b.2b.2a: internal, scoped binding lookup for
    # evidence reconstruction. It is NOT a result-access capability.
    ProductResultBinding = Struct.new(:journal, :source_message_id, :fingerprint, keyword_init: true)
    ProductResult = Struct.new(:id, :state, :sequence, :policy_revision, :source_message_id,
      :step_id, :fact_id, :question, :reason, keyword_init: true) do
      def fact_verified? = false
      def paid_authorized? = false
      def send_authorized? = false
    end

    def observe_product_result_binding!(actor:, room:, id:)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?
      invalid! unless id.instance_of?(Integer) && id.positive?

      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          run = AiDialogueSimulation.joins(:ai_dialogue_policy_revision)
            .where(ai_dialogue_policy_revisions: {room_id: current.id, user_id: actor.id,
              publication_origin: "product_setup", mode: "suggest"})
            .where.not(activation_event_id: nil).find_by(id: id)
          raise Errors::Unauthorized unless run

          machine = replay!(run)
          row = run.ai_dialogue_policy_revision
          config = row.snapshot.configuration
          invalid! unless machine.sequence == 5 && %i[awaiting_approval escalated].include?(machine.state) &&
            config&.product_goal_source == DialogueConfiguration::SHARED_GOAL &&
            config.product_preset == DialogueConfiguration::PRODUCT_PRESET
          event = run.ai_dialogue_simulation_events.find_by!(sequence: machine.sequence)
          fingerprint = event.product_evidence_fingerprint
          invalid! unless fingerprint.instance_of?(String) && fingerprint.match?(/\A[0-9a-f]{64}\z/) &&
            ((machine.state == :awaiting_approval && event.event == "plan_suggestion") ||
              (machine.state == :escalated && event.event == "escalate"))
          invalid! if product_planning_block(run, row, config, actor, current)
          ProductResultBinding.new(journal: snapshot(run, machine), source_message_id: run.source_message_id,
            fingerprint: fingerprint.dup.freeze).freeze
        end
      end
    end

    # No caller-supplied result, evidence hash, source ID or script text.
    # Reconstruct the saved question from immutable reviewed policy only
    # after the exact pre-transition evidence is rebuilt under locks.
    # No mutation, approval, generation, verified facts or Send.
    def read_product_result!(actor:, room:, id:)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?

      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          binding = observe_product_result_binding!(actor: actor, room: current, id: id)
          fresh = DialogueEvidenceObservation.new.revalidate_recorded_product!(actor: actor, room: current, id: id)
          invalid! unless fresh.fingerprint == binding.fingerprint && fresh.source_message_id == binding.source_message_id
          state = binding.journal
          details = if state.state == :awaiting_approval
            run = AiDialogueSimulation.find_by!(id: state.id)
            plan = run.ai_dialogue_policy_revision.snapshot.configuration.script.evaluate(facts: {})
            invalid! unless plan.status == :ask
            {step_id: plan.step_id, fact_id: plan.fact_id, question: plan.question, reason: :missing_required_fact}
          else
            {reason: state.stop_reason}
          end
          invalid! unless observe_product_result_binding!(actor: actor, room: current, id: id) == binding
          ProductResult.new(id: state.id, state: state.state, sequence: state.sequence,
            policy_revision: state.policy_revision, source_message_id: binding.source_message_id, **details).freeze
        end
      end
    end

    # C2-READY-04b.5b.2b.2b.1: explicit owner discard, not approval.
    # Like pause/withdrawal, a restrictive stop must remain possible
    # when the original source, evidence, grant or revision is stale.
    # Require current room access and exact pending identity; never
    # disclose the old question, revive a run, or send anything.
    def discard_product_result!(actor:, room:, id:, expected_revision:, expected_sequence:, confirmed:)
      raise Errors::Unauthorized unless (Rails.env.test? || Rails.env.development?) && confirmed == true
      invalid! unless [id, expected_revision, expected_sequence].all? { |value| value.instance_of?(Integer) && value.positive? }

      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          lock_pending_product_owner!(actor, current)
          candidate = pending_product_head(actor, current)
          invalid! unless candidate
          run, machine, row, = candidate
          invalid! unless run.id.eql?(id) && row.revision.eql?(expected_revision) &&
            machine.sequence.eql?(expected_sequence)

          # Explicit rejection uses the existing terminal human-handoff
          # semantics. Do not reconstruct or expose stale evidence here.
          # No automatic failure classification, new approval or policy
          # activation. Only the selected historical journal changes.
          snapshot(run, append!(run, machine, :escalate, reason: "human_takeover"))
        end
      end
    end

    # C2-READY-04b.5b.2b.2b.2a: recover only the pending identity,
    # including when result content is no longer readable. The owner
    # can use this optimistic identity for the explicit restrictive stop.
    PendingProductIdentity = Struct.new(:id, :policy_revision, :sequence, keyword_init: true)

    def observe_pending_product_result!(actor:, room:)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?

      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          lock_pending_product_owner!(actor, current)
          candidate = pending_product_head(actor, current)
          next nil unless candidate

          run, machine, row, = candidate
          PendingProductIdentity.new(id: run.id, policy_revision: row.revision,
            sequence: machine.sequence).freeze
        end
      end
    end

    # 04b.6d.1: one owner-facing preview projection, selected by the
    # canonical pending journal, never by browser run/source IDs. A stale
    # result retains only the exact restrictive discard identity. No raw
    # output, source text, evidence fingerprint, provider or Send authority.
    def read_pending_product_preview!(actor:, room:)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?
      flags = {preview_only: true, runtime_status: :unavailable,
        paid_authorized: false, send_authorized: false}.freeze
      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          # Acquire the canonical accounting user lock before journal and
          # dependency reads, including nested capacity observation.
          raise Errors::Unauthorized unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          identity = observe_pending_product_result!(actor: actor, room: current)
          next flags.merge(status: :empty, discard: nil, question: nil).freeze unless identity
          discard = {id: identity.id, expected_revision: identity.policy_revision,
            expected_sequence: identity.sequence}.freeze
          result = begin
            read_product_result!(actor: actor, room: current, id: identity.id)
          rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
            nil
          end
          # Even on a failed content read, only disclose the currently
          # authorized owner's pending identity under the same room lock.
          invalid! unless observe_pending_product_result!(actor: actor, room: current) == identity
          readable = result && result.id == identity.id && result.state == :awaiting_approval &&
            result.policy_revision == identity.policy_revision && result.sequence == identity.sequence &&
            result.question.is_a?(String) && result.question.present?
          flags.merge(status: readable ? :pending_review : :pending_unavailable,
            discard: discard, question: (result.question.dup.freeze if readable)).freeze
        end
      end
    end

    # Separate, single-step maintenance. Only known authority invalidation
    # or expiry can retire the oldest pending result. In particular, a
    # failed evidence read is NOT proof of permanent invalidation: leave
    # ambiguous fingerprint/coverage errors for explicit owner discard.
    def retire_next_stale_product_result!(actor:, room:)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?

      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          lock_pending_product_owner!(actor, current)
          candidate = pending_product_head(actor, current)
          next nil unless candidate

          run, machine, row, config = candidate
          reason = product_planning_block(run, row, config, actor, current)
          stop = if reason == :event_expired
            "limit_exhausted"
          elsif PRODUCT_CHECKED_PERMISSION_STOPS.include?(reason)
            "permission_changed"
          end
          next nil unless stop

          snapshot(run, append!(run, machine, :fail, reason: stop))
        end
      end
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

    def require_live_reply_boundary!
      raise Errors::Unauthorized unless Rails.env.production?
      db = ActiveRecord::Base.connection
      invalid! unless db.adapter_name == "PostgreSQL" && !db.transaction_open? &&
        db.select_value("SELECT pg_is_in_recovery()") == false &&
        %i[live_send_decision_id live_reply_message_id live_reply_hmac].all? { |column|
          db.column_exists?(:ai_dialogue_simulation_events, column)
        }
    end

    def with_live_reply_room(actor, room, proposal_id, decision_id)
      invalid! unless [proposal_id, decision_id].all? { |id|
        id.instance_of?(Integer) && id.between?(1, DialoguePaidRequestBinding::MAX_ID)
      }
      ActiveRecord::Base.transaction(requires_new: true) do
        with_room(actor, room) do |current|
          scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          invalid! unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          proposal = AiDialogueLiveOwnerProposal.where(room_id: current.id, owner_id: actor.id).lock.find_by(id: proposal_id)
          invalid! unless proposal
          yield current, scope, proposal
        end
      end
    end

    def live_reply_enabled!
      raise Errors::Unauthorized unless ENV[DialogueLiveSendDecisions::ENV_KEY] == "1" &&
        ENV[DialogueLiveDispatch::ENV_KEY] == "1" && ENV[PostgresUsageLedger::LIVE_INTENT_ENV] == "1"
    end

    def live_reply_event(proposal)
      AiDialogueSimulationEvent.find_by(ai_dialogue_simulation_id: proposal.ai_dialogue_simulation_id,
        event: DialogueStateMachine::LIVE_REPLY_EVENT.to_s)
    end

    # Bind immutable causal, decision and accounting identities and the
    # actual INSERT ID. The candidate FAQ HMAC covers the exact answer;
    # no message body or raw provider payload is persisted in the journal.
    # Historical verification intentionally does not depend on current
    # message existence, proposal status or current provider authorization.
    def live_reply_signature(run, proposal, decision, message_id, sequence)
      identity = ["dialogue-live-reply-v1", run.id, sequence, run.source_message_id, run.source_version,
        run.ai_dialogue_policy_revision_id, run.consent_event_id, run.activation_event_id, run.script_sha256,
        proposal.id, proposal.owner_id, proposal.room_id, proposal.ai_usage_reservation_id,
        proposal.request_hmac, proposal.response_hmac, proposal.faq_hmac,
        decision.id, decision.delivery_hmac, decision.decision_hmac,
        decision.decided_at.utc.iso8601(6), message_id]
      key = Rails.application.key_generator.generate_key("ai-dialogue-live-reply-v1", 32)
      OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(identity))
    end

    def verify_live_reply_event!(run, event)
      policy = run.ai_dialogue_policy_revision
      invalid! unless policy.pilot_live? && run.activation_event_id.present? &&
        event.ai_dialogue_simulation_id == run.id && event.event == DialogueStateMachine::LIVE_REPLY_EVENT.to_s && event.state == "live_reply_committed" &&
        event.sequence == 6 && event.live_reply_message_id&.positive? &&
        event.live_reply_hmac&.match?(DialoguePaidRequestBinding::SHA)
      proposal = AiDialogueLiveOwnerProposal.find_by(ai_dialogue_simulation_id: run.id,
        owner_id: policy.user_id, room_id: policy.room_id,
        ai_dialogue_policy_revision_id: policy.id, source_message_id: run.source_message_id)
      invalid! unless proposal
      decision = AiDialogueLiveSendDecision.find_by(id: event.live_send_decision_id,
        ai_dialogue_live_owner_proposal_id: proposal.id, granted: true)
      invalid! unless decision && decision.previous_decision_id.nil? && decision.decided_at &&
        ActiveSupport::SecurityUtils.secure_compare(event.live_reply_hmac,
          live_reply_signature(run, proposal, decision, event.live_reply_message_id, event.sequence))
      proposal
    end

    def live_reply_snapshot!(proposal, event, decision_id, status:)
      run = proposal.ai_dialogue_simulation
      verified = verify_live_reply_event!(run, event)
      invalid! unless verified.id == proposal.id && event.live_send_decision_id == decision_id &&
        replay!(run).state == :live_reply_committed
      receipt = AiDialogueOwnerReceipt.find_by(ai_dialogue_simulation_event_id: event.id,
        ai_dialogue_policy_revision_id: nil)
      invalid! unless receipt
      # "Committed" means the original database message, not that a
      # customer saw a broadcast or that the historical body still exists.
      present = Message.exists?(id: event.live_reply_message_id, room_id: proposal.room_id, user_id: proposal.owner_id)
      {status: status, message_id: event.live_reply_message_id, message_present: present,
        event_id: event.id, owner_receipt_id: receipt.id, paid_authorized: false,
        send_authorized: false, retry_authorized: false}.freeze
    end

    def with_live_receipt_room(actor, room)
      require_live_reply_boundary!
      with_room(actor, room) do |current|
        scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
        invalid! unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
        yield current, scope
      end
    end

    def live_receipt_events(room, scope)
      AiDialogueSimulationEvent.joins(ai_dialogue_simulation: :ai_dialogue_policy_revision)
        .where(ai_dialogue_policy_revisions: {room_id: room.id, user_id: scope.owner_id,
          peer_id: scope.customer_id, publication_origin: "product_setup"})
        .where(event: DialogueStateMachine::LIVE_REPLY_EVENT.to_s)
    end

    def live_owner_receipt_snapshot!(event)
      proposal = verify_live_reply_event!(event.ai_dialogue_simulation, event)
      outcome = live_reply_snapshot!(proposal, event, event.live_send_decision_id, status: :committed)
      receipt = AiDialogueOwnerReceipt.find(outcome.fetch(:owner_receipt_id))
      {event_id: event.id, receipt_id: receipt.id, message_id: outcome.fetch(:message_id),
        message_present: outcome.fetch(:message_present), committed_at: event.created_at.utc.iso8601(6),
        receipt_status: receipt.acknowledged_at ? :acknowledged : :pending,
        acknowledged_at: receipt.acknowledged_at&.utc&.iso8601(6),
        external_delivery_status: :not_attempted,
        paid_authorized: false, send_authorized: false, retry_authorized: false}.freeze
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

    def require_candidate!(actor, room, source, revision)
      decision = DialoguePolicyStore.new.check_current(actor: actor, room: room,
        source_message_id: source, expected_revision: revision)
      invalid! unless decision.status == :dry_run_candidate
    end

    def owned!(actor, room, id)
      invalid! unless id.instance_of?(Integer) && id.positive?
      # All existing read/advance entry points are offline only, including
      # STOP events. Product records cannot enter synthetic execution.
      AiDialogueSimulation.joins(:ai_dialogue_policy_revision)
        .where(ai_dialogue_policy_revisions: {room_id: room.id, user_id: actor.id})
        .where.not(ai_dialogue_policy_revisions: {publication_origin: "product_setup"})
        .where(activation_event_id: nil)
        .find_by(id: id) || raise(Errors::Unauthorized)
    end

    def lock_product_intake_dependencies!(actor, room, configuration, source_id)
      # Reuse the lock order of canonical room-bound policy writers and
      # the ledger's dependency locks. PersonalEnablement serializes on
      # User, so acquire that row even when no setting row exists.
      invalid! unless User.where(id: actor.id).select(:id).lock("FOR SHARE").first
      Participant.where(room_id: room.id).order(:id).select(:id).lock("FOR SHARE").load
      AiRoomContextConsent.where(room_id: room.id).order(:id).select(:id).lock("FOR SHARE").load
      invalid! unless Message.where(room_id: room.id, id: source_id).select(:id).lock("FOR SHARE").first
      invalid! unless RoomAiInstructionRevision.where(room_id: room.id)
        .order(revision_number: :desc).select(:id).lock("FOR SHARE").first
      if configuration.knowledge_receipt
        ids = configuration.knowledge_receipt.fetch("ids")
        rows = AiKnowledgeAsset.where(room_id: room.id, id: ids).order(:id)
          .select(:id).lock("FOR SHARE").load
        invalid! unless rows.size == ids.size
      end
    end

    def lock_pending_product_owner!(actor, room)
      raise Errors::Unauthorized unless User.where(id: actor.id).select(:id).lock("FOR SHARE").first
      Participant.where(room_id: room.id).order(:id).select(:id).lock("FOR SHARE").load
      raise Errors::Unauthorized unless room.direct_message? && room.accessible_to?(actor)
    end

    def pending_product_head(actor, room)
      last = pending_product_results(actor, room).order(:ai_dialogue_simulation_id).first
      return nil unless last

      run = last.ai_dialogue_simulation
      machine = replay!(run)
      row = run.ai_dialogue_policy_revision
      config = row.snapshot.configuration
      invalid! unless machine.sequence == 5 && last.sequence == machine.sequence &&
        machine.state == :awaiting_approval && row.mode == "suggest" &&
        config&.product_goal_source == DialogueConfiguration::SHARED_GOAL &&
        config.product_preset == DialogueConfiguration::PRODUCT_PRESET &&
        last.event == "plan_suggestion" && last.product_evidence_fingerprint&.match?(/\A[0-9a-f]{64}\z/)
      [run, machine, row, config]
    end

    def pending_product_results(actor, room)
      AiDialogueSimulationEvent.joins(ai_dialogue_simulation: :ai_dialogue_policy_revision)
        .where(ai_dialogue_policy_revisions: {room_id: room.id, user_id: actor.id, publication_origin: "product_setup", mode: "suggest"})
        .where.not(ai_dialogue_simulations: {activation_event_id: nil})
        .where(state: "awaiting_approval").where(DialogueOfflinePoller::LATEST_ONLY)
    end

    def terminalizable_settled_hold?(run, room, actor, handoff: nil)
      hold = AiUsageReservation.lock.find_by(dialogue_simulation_id: run.id,
        room_id: room.id, user_id: actor.id)
      return false unless hold && hold.state == "settled" &&
        hold.purpose == DialogueRuntimeLimits::PURPOSE &&
        hold.reserved_ticks == PostgresUsageLedger::REQUEST_TICKS &&
        hold.live_paid_grant_event_id.present? &&
        hold.live_dispatch_intent_at.present? &&
        hold.live_dispatch_intent_at == hold.uncertain_at &&
        hold.live_dispatch_intent_at >= hold.created_at &&
        hold.live_dispatch_request_hmac&.match?(DialoguePaidRequestBinding::SHA) &&
        hold.live_dispatch_evidence_fingerprint&.match?(DialoguePaidRequestBinding::SHA) &&
        hold.live_response_origin == "http_observed" &&
        hold.live_response_status == "structure_observed" &&
        hold.live_response_retention == "enabled" &&
        hold.live_response_cost_ticks&.between?(1, hold.reserved_ticks) &&
        hold.actual_ticks == hold.live_response_cost_ticks &&
        hold.allocated_ticks == hold.actual_ticks &&
        hold.settled_at.present? && hold.live_response_observed_at.present? &&
        hold.settled_at >= hold.live_response_observed_at &&
        hold.live_structured_response_hmac&.match?(DialoguePaidRequestBinding::SHA) &&
        hold.live_tls_exchange_hmac&.match?(DialoguePaidRequestBinding::SHA) &&
        DialoguePaidRequestBinding.live_response_observation_integrity_valid?(hold, require_scope: true)

      return false if handoff && (hold.id != handoff.ai_usage_reservation_id ||
        hold.live_dispatch_request_hmac != handoff.request_hmac ||
        hold.live_structured_response_hmac != handoff.response_hmac)

      AiDialoguePaidGrantEvent.exists?(id: hold.live_paid_grant_event_id,
        ai_dialogue_policy_revision_id: run.ai_dialogue_policy_revision_id,
        activation_event_id: run.activation_event_id, origin: DialogueLivePaidGrant::ORIGIN,
        granted: true)
    end

    def terminal_stop_reason(reason)
      return "limit_exhausted" if %i[event_expired spend_limit_reached turn_limit_reached grant_limit_reached].include?(reason)
      return "permission_changed" if (PRODUCT_CHECKED_PERMISSION_STOPS +
        %i[pilot_scope_changed human_takeover source_changed]).include?(reason)
      nil
    end

    def stale_live_head_dependents!(run)
      proposal = AiDialogueLiveOwnerProposal.where(ai_dialogue_simulation_id: run.id).lock.first
      if proposal && %w[pending accepted].include?(proposal.status)
        proposal.update!(status: "stale", reviewed_at: Time.current)
      end
      handoff = AiDialogueLiveOperatorHandoff.where(ai_dialogue_simulation_id: run.id).lock.first
      if handoff && %w[pending acknowledged].include?(handoff.status)
        handoff.update!(status: "stale", acknowledged_at: Time.current)
      end
    end

    def pilot_claim_result(status, **attributes)
      {status: status, paid_authorized: false, send_authorized: false}.merge(attributes).freeze
    end

    def pilot_claim_head(actor, room)
      last = AiDialogueSimulationEvent.joins(ai_dialogue_simulation: :ai_dialogue_policy_revision)
        .where(ai_dialogue_policy_revisions: {room_id: room.id, user_id: actor.id,
          publication_origin: "product_setup", mode: "auto_limited"})
        .where("ai_dialogue_policy_revisions.configuration ->> 'pilot_origin' = ?", DialogueLivePaidGrant::ORIGIN)
        .where.not(ai_dialogue_simulations: {activation_event_id: nil})
        .where(state: %w[queue_planned context_planned policy_checked generation_planned])
        .where(DialogueOfflinePoller::LATEST_ONLY).order(:ai_dialogue_simulation_id).first
      return unless last
      run = last.ai_dialogue_simulation
      machine = replay!(run)
      row = run.ai_dialogue_policy_revision
      config = row.snapshot.configuration
      invalid! unless row.pilot_live? && config&.script &&
        machine.sequence == last.sequence && machine.state.to_s == last.state
      [run, machine, row, config]
    end

    def pilot_claim_block(run, row, config, actor, room, claimed: false, intent: false, settled: false)
      lock_product_intake_dependencies!(actor, room, config, run.source_message_id)
      store = DialoguePolicyStore.new
      result = if claimed && settled
        store.observe_pilot_settled_inbound(actor: actor, room: room, run_id: run.id)
      elsif claimed && intent
        store.observe_pilot_intended_inbound(actor: actor, room: room, run_id: run.id)
      elsif claimed
        store.observe_pilot_claimed_inbound(actor: actor, room: room, run_id: run.id)
      else
        store.observe_pilot_armed_inbound(actor: actor, room: room,
          source_message_id: run.source_message_id, expected_revision: row.revision,
          expected_activation_event_id: run.activation_event_id)
      end
      return result.reason || :permission_changed unless result.status == :event_observed
      return :source_changed unless result.revision == row.revision &&
        result.source_message_id == run.source_message_id && result.source_version == run.source_version &&
        result.consent_event_id == run.consent_event_id && result.activation_event_id == run.activation_event_id

      nil
    rescue Errors::InvalidSelection, Errors::Unauthorized, Errors::ConsentRequired
      :permission_changed
    end

    def checked_product_head(actor, room)
      last = AiDialogueSimulationEvent.joins(ai_dialogue_simulation: :ai_dialogue_policy_revision)
        .where(ai_dialogue_policy_revisions: {room_id: room.id, user_id: actor.id, publication_origin: "product_setup", mode: "suggest"})
        .where.not(ai_dialogue_simulations: {activation_event_id: nil})
        .where(state: "policy_checked").where(DialogueOfflinePoller::LATEST_ONLY)
        .order(:ai_dialogue_simulation_id).first
      return nil unless last

      run = last.ai_dialogue_simulation
      machine = replay!(run)
      row = run.ai_dialogue_policy_revision
      config = row.snapshot.configuration
      invalid! unless machine.state == :policy_checked && machine.sequence == last.sequence &&
        row.mode == "suggest" && config&.product_goal_source == DialogueConfiguration::SHARED_GOAL
      [run, machine, row, config]
    end

    def product_planning_block(run, row, config, actor, room, claimed: false, intent: false)
      lock_product_intake_dependencies!(actor, room, config, run.source_message_id)
      store = DialoguePolicyStore.new
      result = if intent
        store.observe_intended_product_inbound(actor: actor, room: room, run_id: run.id)
      elsif claimed
        store.observe_claimed_product_inbound(actor: actor, room: room, run_id: run.id)
      else
        store.observe_armed_product_inbound(actor: actor, room: room,
          source_message_id: run.source_message_id, expected_revision: row.revision,
          expected_activation_event_id: run.activation_event_id)
      end
      return result.reason || :permission_changed unless result.status == :event_observed
      return :permission_changed unless result.revision == row.revision &&
        result.source_message_id == run.source_message_id &&
        result.activation_event_id == run.activation_event_id &&
        result.consent_event_id == run.consent_event_id &&
        result.source_version == run.source_version

      nil
    rescue Errors::InvalidSelection, Errors::Unauthorized, Errors::ConsentRequired
      :permission_changed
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
        if row.event == DialogueStateMachine::LIVE_REPLY_EVENT.to_s
          verify_live_reply_event!(run, row)
          allowed += [DialogueStateMachine::LIVE_REPLY_EVENT]
        end
        event = allowed.find { |value| value.to_s == row.event }
        invalid! unless event && row.sequence == machine.sequence + 1
        machine = machine.transition(event: event, expected_sequence: machine.sequence,
          expected_policy_revision: machine.policy_revision, reason: row.reason)
        invalid! unless machine.state.to_s == row.state
      end
      machine
    end

    def append!(run, machine, event, reason: nil, product_evidence_fingerprint: nil)
      next_machine = machine.transition(event: event, expected_sequence: machine.sequence,
        expected_policy_revision: machine.policy_revision, reason: reason)
      attributes = {ai_dialogue_simulation: run, sequence: next_machine.sequence,
        event: event.to_s, state: next_machine.state.to_s, reason: next_machine.stop_reason}
      if product_evidence_fingerprint
        invalid! unless run.activation_event_id.present? &&
          run.ai_dialogue_policy_revision.product_setup? &&
          product_evidence_fingerprint.instance_of?(String) &&
          product_evidence_fingerprint.match?(/\A[0-9a-f]{64}\z/)
        attributes[:product_evidence_fingerprint] = product_evidence_fingerprint
      end
      AiDialogueSimulationEvent.create!(**attributes)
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
