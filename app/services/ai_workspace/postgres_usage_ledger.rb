# frozen_string_literal: true

require "digest"
require "securerandom"

module AiWorkspace
  # S6 first slice: PostgreSQL transaction-scoped advisory lock serializes
  # ALL reservations and settlements across web/worker processes. This is
  # accounting only, NOT provider authorization or a live production gateway.
  #
  # Unknown billing outcomes KEEP the full reservation. Never automatically
  # expire or refund them, including across a period boundary. Manual
  # reconciliation needs a separately audited feature.
  class PostgresUsageLedger
    REQUEST_TICKS = 1_000_000_000 # $0.10 in units of 1e-10 USD
    USER_DAILY_TICKS = 3_000_000_000
    USER_MONTHLY_TICKS = 10_000_000_000
    ROOM_MONTHLY_TICKS = 10_000_000_000
    GLOBAL_MONTHLY_TICKS = 20_000_000_000
    USER_OUTSTANDING_TICKS = 3_000_000_000
    GLOBAL_OUTSTANDING_TICKS = 20_000_000_000
    REQUEST_ID = LocalBudgetLedger::REQUEST_ID
    PG_LOCK_KEY = 7_223_918_271_981 # project-wide constant; never derived from user input

    Reservation = Struct.new(:id, :request_key_hash, :reserved_ticks,
      :state, keyword_init: true)

    def initialize(clock: -> { Time.current.utc }, legacy_path: nil)
      @clock = clock
      @legacy_path = legacy_path || if Rails.env.test?
        Rails.root.join("tmp", "ai_h3_local_budget_test_#{Process.pid}.json")
      else
        Rails.root.join("storage", "ai_h3_local_budget.json")
      end
    end

    def reserve!(actor:, room:, request_id:, purpose:, operation_fingerprint: nil)
      validate_request!(actor: actor, room: room, request_id: request_id, purpose: purpose)
      with_reservation_scope(actor, room) do |current|
        reserve_accounting!(actor: actor, room: current, request_id: request_id,
          purpose: purpose, operation_fingerprint: operation_fingerprint)
      end
    end

    # Read-only capacity observation using the same global accounting lock
    # and quota predicate as reserve!. Not a reservation, credential or
    # promise that the next claim succeeds. No tenant/global totals exposed.
    def observe_capacity(actor:, room:)
      return :usage_unavailable unless actor.is_a?(User) && actor.persisted? &&
        room.is_a?(Room) && room.persisted?

      with_reservation_scope(actor, room) do |current|
        locked_transaction do
          LegacyBudgetCutover.assert_clear!(path: @legacy_path) if Rails.env.development? || Rails.env.test?
          quota_exhausted?(actor, current, @clock.call.utc) ? :shared_budget_unavailable : nil
        end
      end
    rescue Errors::BudgetExceeded, ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      :usage_unavailable
    end

    # P1-A2b: one durable, FIFO live accounting claim. No source, grant,
    # amount or precomputed authority is accepted from the caller. Both
    # the hold and journal planning commit or roll back together.
    # The result is metadata, never a Reservation or a dispatch handle.
    def claim_next_pilot_attempt!(actor:, room:)
      raise Errors::Unauthorized unless Rails.env.production? &&
        actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
      with_reservation_scope(actor, room) do |current|
        DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
        db = ActiveRecord::Base.connection
        deny! unless db.adapter_name == "PostgreSQL" && db.select_value("SELECT pg_is_in_recovery()") == false &&
          db.column_exists?(:ai_usage_reservations, :live_paid_grant_event_id)

        journal = DialogueSimulationJournal.new
        candidate = journal.prepare_next_pilot_claim!(actor: actor, room: current)
        next candidate unless candidate[:status] == :ready
        run = AiDialogueSimulation.joins(:ai_dialogue_policy_revision)
          .where(ai_dialogue_policy_revisions: {room_id: current.id, user_id: actor.id, publication_origin: "product_setup"})
          .find_by(id: candidate[:run_id])
        deny! unless run

        # Preparation acquired source/dependency locks before the shared
        # advisory lock. Never take the accounting lock first.
        locked_transaction do
          grant = DialogueLivePaidGrant.new.observe(actor: actor, room: current)
          fingerprint = DialogueLiveClaimBinding.fingerprint(run: run, grant: grant)
          deny! unless fingerprint && grant[:event_id] == candidate[:grant_event_id] &&
            grant[:fingerprint] == candidate[:grant_fingerprint] &&
            DialogueLiveClaimBinding.source_after_grant?(run: run, grant: grant)
          deny! if AiUsageReservation.where(user_id: actor.id, state: %w[reserved uncertain]).exists? ||
            live_grant_exhausted?(grant, additional_turns: 1, additional_ticks: REQUEST_TICKS)
          reservation = reserve_accounting!(actor: actor, room: current,
            request_id: DialogueLiveClaimBinding.request_id(fingerprint),
            purpose: DialogueRuntimeLimits::PURPOSE, operation_fingerprint: fingerprint,
            dialogue_simulation_id: run.id, live_paid_grant_event_id: grant[:event_id], paid_period_id: grant[:paid_period_id])
          result = journal.complete_next_pilot_claim!(actor: actor, room: current, run_id: run.id)
          deny! unless result[:status] == :claimed
          result.merge(reservation_id: reservation.id).freeze
        end
      end
    end

    # Re-admit only the exact own persisted live hold for a read/transition.
    # It already counts in grant, policy and shared budgets. No extra
    # allocation and no implicit refund on revoke, expiry or restart.
    def observe_live_pilot_hold_capacity(actor:, room:, policy:, run:)
      observe_live_pilot_allocation_capacity(actor: actor, room: room, policy: policy, run: run, phase: :reserved)
    end

    def observe_live_pilot_intent_capacity(actor:, room:, policy:, run:)
      observe_live_pilot_allocation_capacity(actor: actor, room: room, policy: policy, run: run, phase: :intended)
    end

    # No new allocation or dispatch after settlement. Revalidate the same
    # grant, limits, source and native receipt before owner delivery review.
    def observe_live_pilot_settled_capacity(actor:, room:, policy:, run:)
      observe_live_pilot_allocation_capacity(actor: actor, room: room, policy: policy, run: run, phase: :settled)
    end

    private def observe_live_pilot_allocation_capacity(actor:, room:, policy:, run:, phase:)
      return :usage_unavailable unless Rails.env.production? &&
        policy&.pilot_live? && policy.id == run.ai_dialogue_policy_revision_id &&
        policy.user_id == actor.id && policy.room_id == room.id
      with_reservation_scope(actor, room) do |current|
        locked_transaction do
          grant = DialogueLivePaidGrant.new.observe(actor: actor, room: current)
          hold = AiUsageReservation.lock.find_by(dialogue_simulation_id: run.id)
          identity = {actor: actor, room: current, run: run, grant: grant}
          exact = case phase
          when :reserved then DialogueLiveClaimBinding.exact_hold?(hold, **identity)
          when :intended then DialogueLiveClaimBinding.exact_intent_hold?(hold, **identity)
          when :settled then DialogueLiveClaimBinding.exact_settled_hold?(hold, **identity)
          end
          next :claim_changed unless exact && DialogueLiveClaimBinding.source_after_grant?(run: run, grant: grant)
          now = Time.current.utc
          config = policy.snapshot
          created = current.messages.where(id: run.source_message_id).pick(:created_at)
          next :event_expired unless created && created >= config.enabled_at && created <= now &&
            created > DialogueRuntimeLimits.event_cutoff(policy: config, now: now)
          next :claim_changed unless hold.created_at >= created && hold.created_at <= now &&
            hold.created_at < grant[:expires_at] && hold.day_utc == now.to_date &&
            hold.month_utc == now.to_date.beginning_of_month
          next :claim_changed if phase != :reserved &&
            (hold.live_dispatch_intent_at > now || hold.live_dispatch_intent_at >= grant[:expires_at])
          next :claim_changed if phase == :settled && (hold.settled_at > now || hold.settled_at >= grant[:expires_at])
          next :outstanding_usage if AiUsageReservation.where(user_id: actor.id, state: %w[reserved uncertain])
            .where.not(id: hold.id).exists?
          usage = AiUsageReservation.where(user_id: actor.id, room_id: current.id, purpose: DialogueRuntimeLimits::PURPOSE)
          current_usage = usage.where("created_at >= ?", config.enabled_at)
          next :turn_limit_reached if current_usage.count > config.max_turns
          next :spend_limit_reached if current_usage.sum(:allocated_ticks) > config.max_spend_ticks
          next :grant_limit_reached if live_grant_exhausted?(grant, additional_turns: 0, additional_ticks: 0)
          prior = usage.where.not(id: hold.id).maximum(:created_at)
          next :cooldown_active if prior && hold.created_at - prior < DialogueRuntimeLimits::COOLDOWN_SECONDS
          quota_exhausted?(actor, current, now, additional_ticks: 0) ? :shared_budget_unavailable : nil
        end
      end
    rescue Errors::BudgetExceeded, ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      :usage_unavailable
    end

    private def live_grant_exhausted?(grant, additional_turns:, additional_ticks:)
      return true unless grant[:status] == :current && grant[:max_request_ticks] == REQUEST_TICKS
      usage = AiUsageReservation.where(live_paid_grant_event_id: grant[:event_id])
      period = AiDialoguePaidPeriod.find_by(id: grant[:paid_period_id])
      return true unless period&.current_at?(Time.current.utc)
      period_usage = AiUsageReservation.where(paid_period_id: period.id)
      usage.count + additional_turns > grant[:max_turns] ||
        usage.sum(:allocated_ticks) + additional_ticks > grant[:max_total_ticks] ||
        period_usage.count + additional_turns > period.max_turns ||
        period_usage.sum(:allocated_ticks) + additional_ticks > period.max_total_ticks
    end

    # Exact own hold already counts in all accounting sums, no extra turn.
    # Other unresolved user holds conservatively block this test path.
    def observe_product_test_hold_capacity(actor:, room:, policy:, run:)
      observe_product_test_attributed_capacity(actor: actor, room: room, policy: policy, run: run, intent: false)
    end

    def observe_product_test_intent_capacity(actor:, room:, policy:, run:)
      observe_product_test_attributed_capacity(actor: actor, room: room, policy: policy, run: run, intent: true)
    end

    private def observe_product_test_attributed_capacity(actor:, room:, policy:, run:, intent:)
      return :usage_unavailable unless DialogueProductClaimObservation.test_database?
      with_reservation_scope(actor, room) do |current|
        locked_transaction do
          LegacyBudgetCutover.assert_clear!(path: @legacy_path)
          hold = AiUsageReservation.lock.find_by(dialogue_simulation_id: run.id)
          exact = intent ? DialogueProductClaimObservation.exact_intent_hold?(hold,
            actor: actor, room: current, policy: policy, run: run) :
            DialogueProductClaimObservation.exact_hold?(hold, actor: actor, room: current, policy: policy, run: run)
          next :claim_changed unless exact
          now = @clock.call.utc
          next :claim_changed if intent && hold.product_test_dispatch_intent_at > now
          config = policy.snapshot
          created = current.messages.where(id: run.source_message_id).pick(:created_at)
          next :event_expired unless created && created >= config.enabled_at && created <= now &&
            created > DialogueRuntimeLimits.event_cutoff(policy: config, now: now)
          next :claim_changed unless hold.created_at >= config.enabled_at && hold.created_at <= now &&
            hold.day_utc == now.to_date && hold.month_utc == now.to_date.beginning_of_month
          next :outstanding_usage if AiUsageReservation.where(user_id: actor.id, state: %w[reserved uncertain])
            .where.not(id: hold.id).exists?
          usage = AiUsageReservation.where(user_id: actor.id, room_id: current.id, purpose: DialogueRuntimeLimits::PURPOSE)
          current_usage = usage.where("created_at >= ?", config.enabled_at)
          next :turn_limit_reached if current_usage.count > config.max_turns
          next :spend_limit_reached if current_usage.sum(:allocated_ticks) > config.max_spend_ticks
          prior = usage.where.not(id: hold.id).maximum(:created_at)
          next :cooldown_active if prior && hold.created_at - prior < DialogueRuntimeLimits::COOLDOWN_SECONDS
          quota_exhausted?(actor, current, now, additional_ticks: 0) ? :shared_budget_unavailable : nil
        end
      end
    rescue Errors::BudgetExceeded, ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      :usage_unavailable
    end

    # Synthetic DIA3c.2 accounting rehearsal only. A ledger row is the
    # durable claim, with a unique historical simulation identity. This
    # never returns a provider reservation handle or authorizes dispatch.
    # Some dependency writers still do not take the room lock; real
    # production authorization is intentionally unavailable.
    def reserve_dialogue_test_attempt!(actor:, room:, id:, expected_revision:, expected_sequence:, confirmed:)
      raise Errors::Unauthorized unless Rails.env.test? && confirmed == true
      scope = DialogueOfflineScope.current
      raise Errors::Unauthorized unless scope && actor.is_a?(User) && actor.persisted? &&
        actor.id == scope.actor_id && room.is_a?(Room) && room.persisted? && room.id == scope.room_id

      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)

        # Own an outer savepoint so the room lock and global accounting
        # lock cover revalidation and INSERT, even inside a caller txn.
        with_reservation_scope(actor, current) do |current|
          lock_dialogue_dependencies!(actor, current, scope, id)
          locked_transaction do
            readiness = DialogueAttemptReadiness.new.inspect_attempt(actor: actor, room: current,
              id: id, expected_revision: expected_revision, expected_sequence: expected_sequence)
            deny! unless readiness.status == :offline_candidate
            # Stable UUID-shaped internal request key, never caller input.
            key = readiness.fingerprint[0, 32]
            request_id = [key[0, 8], key[8, 4], key[12, 4], key[16, 4], key[20, 12]].join("-")
            reservation = reserve_accounting!(actor: actor, room: current, request_id: request_id,
              purpose: readiness.purpose, operation_fingerprint: readiness.fingerprint,
              dialogue_simulation_id: id)
            # Deliberately not a Reservation; cannot be passed to settle!,
            # mark_uncertain! or the generation gateway.
            {status: :synthetic_reserved, reservation_id: reservation.id,
              paid_authorized: false, send_authorized: false}.freeze
          end
        end
      end
    end

    # C2-READY-04b.6c.2: product-shaped accounting claim, isolated test
    # databases ONLY. No real provider, budget authorization or Send.
    # Same ledger, same global lock and unique run attribution. Unlike
    # the historical synthetic path, persist the exact product evidence.
    # The returned receipt deliberately cannot settle or dispatch.
    def reserve_product_test_attempt!(actor:, room:, observation:, confirmed:)
      raise Errors::Unauthorized unless Rails.env.test? && confirmed == true &&
        actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
      raise Errors::InvalidSelection unless observation.instance_of?(DialogueProductAttemptReadiness::Observation) &&
        observation.status == :candidate_observed

      with_reservation_scope(actor, room) do |current|
        db = ActiveRecord::Base.connection
        raise Errors::Unauthorized unless db.adapter_name == "PostgreSQL" &&
          db.select_value("SELECT current_database()").to_s.match?(/\Aturbo_chat_(?:test(?:[-_]\d+)?|dia3_process_drill)\z/) &&
          db.select_value("SELECT pg_is_in_recovery()") == false
        deny! unless db.column_exists?(:ai_usage_reservations, :product_evidence_fingerprint)

        # Canonical readiness acquires journal dependency locks before
        # the shared ledger lock; keep them through the INSERT. Do not
        # take the accounting lock before rederiving source authority.
        fresh = DialogueProductAttemptReadiness.new.revalidate_next!(
          actor: actor, room: current, observation: observation)
        deny! unless fresh.purpose == DialogueRuntimeLimits::PURPOSE &&
          fresh.reservation_ticks == REQUEST_TICKS
        key = fresh.attempt_fingerprint[0, 32]
        request_id = [key[0, 8], key[8, 4], key[12, 4], key[16, 4], key[20, 12]].join("-")
        reservation = reserve_accounting!(actor: actor, room: current, request_id: request_id,
          purpose: fresh.purpose, operation_fingerprint: fresh.attempt_fingerprint,
          dialogue_simulation_id: fresh.run_id, product_evidence_fingerprint: fresh.evidence_fingerprint)
        {status: :product_test_reserved, reservation_id: reservation.id,
          paid_authorized: false, send_authorized: false}.freeze
      end
    end

    # C2-READY-04b.6c.2b.2b: one-shot TEST intent and uncertainty
    # quarantine in the same accounting transaction. This is not an
    # external-call permit, even after commit. A caller rollback also
    # rolls back this marker; never act on a returned receipt.
    def record_product_test_dispatch_intent!(actor:, room:, observation:, confirmed:)
      raise Errors::Unauthorized unless confirmed == true && DialogueProductClaimObservation.test_database? &&
        actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
      raise Errors::InvalidSelection unless observation.instance_of?(DialogueProductClaimObservation::Snapshot) &&
        observation.status == :claim_observed

      with_reservation_scope(actor, room) do |current|
        deny! unless ActiveRecord::Base.connection.column_exists?(:ai_usage_reservations, :product_test_dispatch_intent_at)
        # Reacquire source/dependency locks BEFORE the global ledger lock.
        # Existing observer retains them, including accounting lock, until
        # this outer transaction ends. No provider code runs here.
        fresh = DialogueProductClaimObservation.new.observe_next!(actor: actor, room: current)
        raise Errors::InvalidSelection unless fresh == observation
        locked_transaction do
          hold = AiUsageReservation.lock.find_by(id: fresh.reservation_id)
          run = AiDialogueSimulation.find_by(id: fresh.run_id)
          deny! unless run && DialogueProductClaimObservation.exact_hold?(hold, actor: actor,
            room: current, policy: run.ai_dialogue_policy_revision, run: run) &&
            hold.product_evidence_fingerprint == fresh.evidence_fingerprint &&
            hold.operation_fingerprint == fresh.attempt_fingerprint &&
            hold.product_test_dispatch_intent_at.nil?
          now = @clock.call.utc
          deny! unless now >= hold.created_at && hold.day_utc == now.to_date &&
            hold.month_utc == now.to_date.beginning_of_month
          # Commit intent and quarantine together: a crash cannot leave a
          # reusable reserved claim after intent. No amount is released.
          hold.update!(state: "uncertain", uncertain_at: now, product_test_dispatch_intent_at: now)
          {status: :product_test_intent_recorded, reservation_id: hold.id,
            provider_called: false, paid_authorized: false, send_authorized: false}.freeze
        end
      end
    end

    # P1-B1: durable production-intent rehearsal. Do not enable this flag
    # on a live deployment before the exact quote/privacy/execution gates.
    # No scheduler, transport or dispatch handle exists here. The full
    # reservation becomes uncertain in the same transaction as the marker;
    # a restart cannot make the request eligible to send or refund.
    LIVE_INTENT_ENV = "DIALOGUE_LIVE_PILOT_INTENT"

    def record_live_pilot_dispatch_intent!(actor:, room:, confirmed:, expected_request_hmac: nil)
      raise Errors::Unauthorized unless Rails.env.production? && confirmed.equal?(true) &&
        ENV[LIVE_INTENT_ENV] == "1" && actor.is_a?(User) && actor.persisted? &&
        room.is_a?(Room) && room.persisted?
      raise Errors::InvalidSelection unless expected_request_hmac.nil? ||
        (expected_request_hmac.instance_of?(String) && DialoguePaidRequestBinding::SHA.match?(expected_request_hmac))
      with_reservation_scope(actor, room) do |current|
        DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
        db = ActiveRecord::Base.connection
        deny! unless db.adapter_name == "PostgreSQL" && db.select_value("SELECT pg_is_in_recovery()") == false &&
          %i[live_dispatch_intent_at live_dispatch_request_hmac live_dispatch_evidence_fingerprint].all? { |column|
            db.column_exists?(:ai_usage_reservations, column)
          }
        # Observer re-selects and locks all dependencies before acquiring
        # the shared accounting lock. No caller-supplied bearer snapshot.
        fresh = DialogueEvidenceObservation.new.observe_next_live_request!(actor: actor, room: current)
        deny! unless fresh && (expected_request_hmac.nil? ||
          ActiveSupport::SecurityUtils.secure_compare(expected_request_hmac, fresh.fetch(:request_hmac)))
        locked_transaction do
          run = AiDialogueSimulation.find_by(id: fresh[:run_id])
          hold = AiUsageReservation.lock.find_by(id: fresh[:reservation_id])
          grant = DialogueLivePaidGrant.new.observe(actor: actor, room: current)
          deny! unless run && DialogueLiveClaimBinding.exact_hold?(hold, actor: actor,
            room: current, run: run, grant: grant) && DialogueLiveClaimBinding.source_after_grant?(run: run, grant: grant) &&
            hold.operation_fingerprint == fresh[:attempt_fingerprint] &&
            hold.live_dispatch_request_hmac.nil? && hold.live_dispatch_evidence_fingerprint.nil?
          now = Time.current.utc
          deny! unless ENV[LIVE_INTENT_ENV] == "1" && now >= hold.created_at &&
            now < grant[:expires_at] && hold.day_utc == now.to_date && hold.month_utc == now.to_date.beginning_of_month
          hold.update!(state: "uncertain", uncertain_at: now, live_dispatch_intent_at: now,
            live_dispatch_request_hmac: fresh.fetch(:request_hmac),
            live_dispatch_evidence_fingerprint: fresh.fetch(:evidence_fingerprint))
          {status: :live_intent_recorded, reservation_id: hold.id, provider_called: false,
            paid_authorized: false, send_authorized: false, retry_authorized: false}.freeze
        end
      end
    end

    # P1-B2b: an accounting observation, not a settlement credential.
    # The dispatch winner records the received adapter result even when
    # consent/scope expired during transport. Never read customer data,
    # regain permission, retry, settle, release or advance the journal here.
    # No parent locks: like settlement this only updates an existing hold.
    def record_live_pilot_response_observation!(prepared:, result:)
      raise Errors::Unauthorized unless Rails.env.production?
      db = ActiveRecord::Base.connection
      deny! unless db.adapter_name == "PostgreSQL" && !db.transaction_open? &&
        db.select_value("SELECT pg_is_in_recovery()") == false
      observed = DialoguePaidRequestBinding.observe_live_response!(prepared: prepared, result: result)
      scope = prepared.scope
      request = observed.fetch(:request_hmac)
      status = observed.fetch(:status) == :structure_observed ? "structure_observed" : observed.fetch(:reason).to_s
      locked_transaction do
        row = AiUsageReservation.lock.find_by(id: prepared.metadata.fetch(:reservation_id))
        deny! unless row && row.user_id == scope.fetch(:actor_id) && row.room_id == scope.fetch(:room_id) &&
          row.dialogue_simulation_id == scope.fetch(:run_id) && row.live_paid_grant_event_id.present? &&
          row.purpose == DialogueRuntimeLimits::PURPOSE &&
          row.operation_fingerprint == scope.fetch(:attempt_fingerprint) &&
          row.live_dispatch_request_hmac == request &&
          row.live_dispatch_evidence_fingerprint == scope.fetch(:evidence_fingerprint) &&
          row.live_dispatch_intent_at.present? && row.live_dispatch_intent_at == row.uncertain_at &&
          row.state == "uncertain" && row.actual_ticks.nil? && row.settled_at.nil? &&
          row.reserved_ticks == observed.fetch(:reserved_ticks) && row.allocated_ticks == row.reserved_ticks &&
          row.has_attribute?(:live_response_observed_at) && row.live_response_observed_at.nil?
        now = Time.current.utc
        now = now.change(usec: now.usec) # match PostgreSQL timestamp precision
        deny! unless now >= row.live_dispatch_intent_at
        row.assign_attributes(live_response_observed_at: now,
          live_response_origin: observed.fetch(:live_response_origin), live_response_status: status,
          live_provider_response_id_hmac: observed.fetch(:provider_response_id_hmac),
          live_structured_response_hmac: observed.fetch(:response_hmac),
          live_response_input_tokens: observed.fetch(:reported_input_tokens),
          live_response_output_tokens: observed.fetch(:reported_output_tokens),
          live_response_cost_ticks: observed.fetch(:reported_cost_ticks))
        if row.live_response_origin == "http_observed"
          deny! unless row.has_attribute?(:live_tls_exchange_hmac) && row.has_attribute?(:live_response_retention)
          proof = observed.fetch(:tls_evidence)
          row.assign_attributes(live_response_retention: proof.fetch(:retention), live_tls_peer_sha256: proof.fetch(:peer_sha256),
            live_tls_body_hmac: proof.fetch(:body_hmac), live_tls_exchange_hmac: proof.fetch(:mac))
        end
        receipt = DialoguePaidRequestBinding.live_response_observation_hmac(row)
        row.live_response_receipt_hmac = receipt
        row.save!
        observed.except(:tls_evidence).merge(receipt_recorded: true, receipt_hmac: receipt).freeze
      end
    end

    # Separate accounting boundary. No caller price, inference, delivery or journal advancement.
    def settle_live_pilot_response!(prepared:, expected_receipt_hmac:)
      raise Errors::Unauthorized unless Rails.env.production?
      db = ActiveRecord::Base.connection
      deny! unless db.adapter_name == "PostgreSQL" && !db.transaction_open? &&
        db.select_value("SELECT pg_is_in_recovery()") == false &&
        prepared.instance_of?(DialogueLiveRequestBinding::Prepared) &&
        expected_receipt_hmac.instance_of?(String) && DialoguePaidRequestBinding::SHA.match?(expected_receipt_hmac)
      scope = prepared.scope
      binding = DialoguePaidRequestBinding.build!(body: prepared.body, **scope)
      deny! unless binding == prepared.binding && binding.fetch(:request_hmac) == prepared.metadata.fetch(:request_hmac)
      finalize_live_receipt!(prepared.metadata.fetch(:reservation_id), expected_receipt_hmac) do |row|
        deny! unless row.user_id == scope.fetch(:actor_id) && row.room_id == scope.fetch(:room_id) &&
          row.dialogue_simulation_id == scope.fetch(:run_id) && row.operation_fingerprint == scope.fetch(:attempt_fingerprint) &&
          row.live_dispatch_request_hmac == binding.fetch(:request_hmac) &&
          row.live_dispatch_evidence_fingerprint == scope.fetch(:evidence_fingerprint) &&
          row.reserved_ticks == binding.fetch(:reserved_ticks)
      end
    rescue KeyError, Errors::InvalidSelection
      deny!
    end

    # Accounting only. A committed v3 receipt authenticates the original allocation
    # without reconstructing customer content or reopening a dispatch intent.
    def recover_live_pilot_settlement!(reservation_id:, expected_receipt_hmac:)
      raise Errors::Unauthorized unless Rails.env.production?
      db = ActiveRecord::Base.connection
      deny! unless db.adapter_name == "PostgreSQL" && !db.transaction_open? &&
        db.select_value("SELECT pg_is_in_recovery()") == false &&
        reservation_id.instance_of?(Integer) && reservation_id.positive? &&
        expected_receipt_hmac.instance_of?(String) && DialoguePaidRequestBinding::SHA.match?(expected_receipt_hmac)
      finalize_live_receipt!(reservation_id, expected_receipt_hmac) do |row|
        deny! unless DialoguePaidRequestBinding.live_response_observation_integrity_valid?(row, require_scope: true)
      end
    end

    private def finalize_live_receipt!(reservation_id, expected_receipt_hmac)
      locked_transaction do
        row = AiUsageReservation.lock.find_by(id: reservation_id)
        deny! unless row && row.live_paid_grant_event_id.present? && row.purpose == DialogueRuntimeLimits::PURPOSE &&
          row.live_dispatch_intent_at.present? && row.live_dispatch_intent_at == row.uncertain_at &&
          row.live_response_origin == "http_observed" && row.live_tls_exchange_hmac.present? &&
          row.live_response_cost_ticks&.positive? &&
          DialoguePaidRequestBinding.live_response_observation_integrity_valid?(row) &&
          ActiveSupport::SecurityUtils.secure_compare(expected_receipt_hmac, row.live_response_receipt_hmac)
        yield row
        actual = row.live_response_cost_ticks
        replay = row.state == "settled"
        if replay
          deny! unless row.actual_ticks == actual && row.allocated_ticks == actual && row.settled_at.present?
        else
          now = Time.current.utc
          deny! unless row.state == "uncertain" && row.actual_ticks.nil? && row.settled_at.nil? &&
            row.allocated_ticks == row.reserved_ticks && now >= row.live_response_observed_at
          row.update!(state: "settled", actual_ticks: actual, allocated_ticks: actual, settled_at: now)
        end
        {status: :settled, already_settled: replay, actual_ticks: actual, overage: actual > row.reserved_ticks,
          retry_authorized: false, send_authorized: false, result_access_authorized: false,
          paid_authorized: false}.freeze
      end
    rescue KeyError, Errors::InvalidSelection
      deny!
    end

    private def reserve_accounting!(actor:, room:, request_id:, purpose:, operation_fingerprint: nil,
        dialogue_simulation_id: nil, product_evidence_fingerprint: nil, live_paid_grant_event_id: nil, paid_period_id: nil)
      deny! unless operation_fingerprint.nil? || (operation_fingerprint.is_a?(String) && operation_fingerprint.match?(/\A[0-9a-f]{64}\z/))
      validate_request!(actor: actor, room: room, request_id: request_id, purpose: purpose)
      at = live_paid_grant_event_id ? Time.current.utc : @clock.call.utc
      today = at.to_date
      month = today.beginning_of_month
      key = Digest::SHA256.hexdigest("#{actor.id}:#{request_id.downcase}")
      result = nil

      locked_transaction do
        # Never give historical development spending a fresh budget.
        LegacyBudgetCutover.assert_clear!(path: @legacy_path) if Rails.env.development? || Rails.env.test?
        # No request ID may be reused, even after settlement. A collision
        # across room/purpose is never an authorization to repeat a call.
        deny! if AiUsageReservation.exists?(request_key_hash: key)
        deny! unless room.reload.accessible_to?(actor)
        if operation_fingerprint
          deny! if AiUsageReservation.where(user_id: actor.id, operation_fingerprint: operation_fingerprint)
            .where("created_at > ?", at - 60.seconds).exists?
        end

        deny! if quota_exhausted?(actor, room, at)

        attributes = {user: actor, room: room, purpose: purpose,
          request_key_hash: key, state: "reserved", day_utc: today, month_utc: month,
          reserved_ticks: REQUEST_TICKS, allocated_ticks: REQUEST_TICKS,
          operation_fingerprint: operation_fingerprint, created_at: at}
        if dialogue_simulation_id
          live = Rails.env.production? && live_paid_grant_event_id.instance_of?(Integer) &&
            live_paid_grant_event_id.positive? && paid_period_id.instance_of?(Integer) &&
            paid_period_id.positive? && product_evidence_fingerprint.nil?
          test = Rails.env.test? && live_paid_grant_event_id.nil? && paid_period_id.nil?
          deny! unless (live || test) && purpose == DialogueRuntimeLimits::PURPOSE &&
            !AiUsageReservation.exists?(dialogue_simulation_id: dialogue_simulation_id) &&
            !AiUsageReservation.exists?(user_id: actor.id, operation_fingerprint: operation_fingerprint)
          attributes[:dialogue_simulation_id] = dialogue_simulation_id
          if live
            attributes[:live_paid_grant_event_id] = live_paid_grant_event_id
            attributes[:paid_period_id] = paid_period_id
          end
        elsif live_paid_grant_event_id || paid_period_id
          deny!
        end
        if product_evidence_fingerprint
          deny! unless Rails.env.test? && dialogue_simulation_id &&
            product_evidence_fingerprint.is_a?(String) && product_evidence_fingerprint.match?(/\A[0-9a-f]{64}\z/)
          attributes[:product_evidence_fingerprint] = product_evidence_fingerprint
        end
        row = AiUsageReservation.create!(attributes)
        result = Reservation.new(id: row.id, request_key_hash: key,
          reserved_ticks: REQUEST_TICKS, state: "reserved").freeze
      end
      result
    end

    # A provider may charge above the reservation. Preserve the *actual*
    # charge before raising; never silently cap, drop or reverse the record.
    # Duplicate settlement with the SAME cost is safe and read-only.
    def settle!(reservation:, cost_ticks:)
      deny! unless reservation.is_a?(Reservation) &&
        cost_ticks.is_a?(Integer) && cost_ticks.between?(0, 9_000_000_000_000_000)
      overage = false

      locked_transaction do
        row = find_reservation!(reservation)
        if row.state == "settled"
          deny! unless row.actual_ticks == cost_ticks
          overage = cost_ticks > row.reserved_ticks
        elsif %w[reserved uncertain].include?(row.state)
          row.update!(state: "settled", actual_ticks: cost_ticks,
            allocated_ticks: cost_ticks, settled_at: @clock.call.utc)
          overage = cost_ticks > row.reserved_ticks
        else
          deny!
        end
      end
      deny! if overage
      true
    end

    # On timeout, 5xx or unknown provider billing: retain the full charge
    # reservation. Repeating the same request ID still fails.
    def mark_uncertain!(reservation:)
      deny! unless reservation.is_a?(Reservation)

      locked_transaction do
        row = find_reservation!(reservation)
        return true if row.state == "uncertain"
        deny! unless row.state == "reserved"

        row.update!(state: "uncertain", uncertain_at: @clock.call.utc)
      end
      true
    end

    private

    # Both reservation entry points acquire the referenced room and user
    # BEFORE the global advisory lock. Otherwise INSERT's FK key-share
    # can wait on a room held by a claimant waiting on that advisory lock.
    # User NO KEY UPDATE also serializes the canonical PersonalEnablement
    # writer; compatible with FK key-share checks. Settlement never takes
    # these parent locks or changes the reservation's scope.
    def quota_exhausted?(actor, room, at, additional_ticks: REQUEST_TICKS)
      today = at.to_date
      month = today.beginning_of_month
      scopes = AiUsageReservation
      monthly = scopes.where(month_utc: month)
      daily_user = scopes.where(user_id: actor.id, day_utc: today)
      monthly_user = monthly.where(user_id: actor.id)
      monthly_room = monthly.where(room_id: room.id)
      outstanding = scopes.where(state: %w[reserved uncertain])
      amounts = [
        [daily_user.sum(:allocated_ticks), USER_DAILY_TICKS],
        [monthly_user.sum(:allocated_ticks), USER_MONTHLY_TICKS],
        [monthly_room.sum(:allocated_ticks), ROOM_MONTHLY_TICKS],
        [monthly.sum(:allocated_ticks), GLOBAL_MONTHLY_TICKS],
        [outstanding.where(user_id: actor.id).sum(:allocated_ticks), USER_OUTSTANDING_TICKS],
        [outstanding.sum(:allocated_ticks), GLOBAL_OUTSTANDING_TICKS]
      ]
      amounts.any? { |used, ceiling| used + additional_ticks > ceiling }
    end

    def with_reservation_scope(actor, room)
      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          deny! unless current && current.accessible_to?(actor)
          deny! unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          yield current
        end
      end
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      deny!
    end

    # Existing rows can be changed by writers that do not explicitly lock
    # the room. Protect the actual metadata rows before taking the global
    # ledger lock, then let canonical readiness re-read every dependency.
    # The room's FOR UPDATE also conflicts with new FK references to it.
    # This is still only the synthetic claim, not a complete dispatch gate.
    def lock_dialogue_dependencies!(actor, room, scope, id)
      deny! unless id.instance_of?(Integer) && id.positive?
      policy = DialogueOfflineScope.current_policy(scope, actor, room)
      deny! unless policy
      run = AiDialogueSimulation.find_by(id: id, ai_dialogue_policy_revision_id: policy.id)
      deny! unless run

      Participant.where(room_id: room.id).order(:id).select(:id).lock("FOR SHARE").load
      AiRoomContextConsent.where(room_id: room.id).order(:id).select(:id).lock("FOR SHARE").load
      AiConversationGoal.where(room_id: room.id, user_id: actor.id).order(:id)
        .select(:id).lock("FOR SHARE").load
      deny! unless Message.where(room_id: room.id, id: run.source_message_id)
        .select(:id).lock("FOR SHARE").first
      # Canonical writers already take the room lock. Also protect existing
      # selected rows from direct updates/deletes before revalidation.
      config = policy.snapshot.configuration
      if config&.instruction_revision
        deny! unless RoomAiInstructionRevision.where(room_id: room.id)
          .order(revision_number: :desc).select(:id).lock("FOR SHARE").first
      end
      if config&.knowledge_receipt
        ids = config.knowledge_receipt.fetch("ids")
        rows = AiKnowledgeAsset.where(room_id: room.id, id: ids).order(:id)
          .select(:id).lock("FOR SHARE").load
        deny! unless rows.size == ids.size
      end
    end

    def locked_transaction
      ActiveRecord::Base.transaction(requires_new: true) do
        # PostgreSQL advisory xact lock: auto-release on commit/rollback.
        # Every mutation in this ledger must take this same lock.
        ActiveRecord::Base.connection.select_value(
          "SELECT pg_advisory_xact_lock(#{PG_LOCK_KEY})"
        )
        yield
      end
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid,
      ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
      raise Errors::BudgetExceeded, "Usage budget unavailable"
    end

    def validate_request!(actor:, room:, request_id:, purpose:)
      deny! unless actor&.persisted? && room&.persisted? &&
        room.accessible_to?(actor) && request_id.is_a?(String) &&
        request_id.match?(REQUEST_ID) && AiUsageReservation::PURPOSES.include?(purpose)
    end

    def find_reservation!(reservation)
      row = AiUsageReservation.lock.find_by(id: reservation.id,
        request_key_hash: reservation.request_key_hash)
      # A generic generation handle must never settle or release either
      # synthetic or product-attributed dialogue holds. Their future
      # accounting lifecycle requires its own durable dispatch proof.
      deny! unless row && row.dialogue_simulation_id.nil? && row.reserved_ticks == reservation.reserved_ticks
      row
    end

    def deny!
      raise Errors::BudgetExceeded, "Usage budget unavailable or exhausted"
    end
  end
end
