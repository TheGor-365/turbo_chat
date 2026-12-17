# frozen_string_literal: true

require "digest"

module AiWorkspace
  # Isolated test-only observation, never a paid dispatch permit.
  class DialogueProductClaimObservation
    Snapshot = Struct.new(:status, :reason, :run_id, :revision, :sequence,
      :reservation_id, :attempt_fingerprint, :evidence_fingerprint, keyword_init: true) do
      def paid_authorized? = false
      def send_authorized? = false
      def retry_authorized? = false
      def settlement_authorized? = false
      def result_access_authorized? = false
    end

    def self.test_database?
      return false unless Rails.env.test?
      db = ActiveRecord::Base.connection
      db.adapter_name == "PostgreSQL" &&
        db.select_value("SELECT current_database()").to_s.match?(/\Aturbo_chat_(?:test(?:[-_]\d+)?|dia3_process_drill)\z/) &&
        db.select_value("SELECT pg_is_in_recovery()") == false
    end

    def self.exact_hold?(hold, actor:, room:, policy:, run:)
      exact_identity?(hold, actor: actor, room: room, policy: policy, run: run) &&
        hold.state == "reserved" && hold.uncertain_at.nil? &&
        (!hold.has_attribute?(:product_test_dispatch_intent_at) || hold.product_test_dispatch_intent_at.nil?)
    end

    # Distinct test-only post-intent identity, never a real dispatch proof.
    def self.exact_intent_hold?(hold, actor:, room:, policy:, run:)
      exact_identity?(hold, actor: actor, room: room, policy: policy, run: run) &&
        hold.state == "uncertain" && hold.has_attribute?(:product_test_dispatch_intent_at) &&
        hold.product_test_dispatch_intent_at.present? &&
        hold.product_test_dispatch_intent_at == hold.uncertain_at &&
        hold.uncertain_at >= hold.created_at
    end

    def self.exact_identity?(hold, actor:, room:, policy:, run:)
      return false unless hold.is_a?(AiUsageReservation) && hold.persisted? &&
        policy.product_setup? && policy.mode == "suggest" &&
        policy.user_id == actor.id && policy.room_id == room.id &&
        run.ai_dialogue_policy_revision_id == policy.id && run.activation_event_id.present?
      fingerprint = DialogueProductAttemptReadiness.fingerprint_for(actor: actor, room: room, policy: policy, run: run)
      key = fingerprint[0, 32]
      request_id = [key[0, 8], key[8, 4], key[12, 4], key[16, 4], key[20, 12]].join("-")
      hold.user_id == actor.id && hold.room_id == room.id && hold.dialogue_simulation_id == run.id &&
        hold.purpose == DialogueRuntimeLimits::PURPOSE && hold.operation_fingerprint == fingerprint &&
        hold.request_key_hash == Digest::SHA256.hexdigest("#{actor.id}:#{request_id}") &&
        hold.product_evidence_fingerprint&.match?(/\A[0-9a-f]{64}\z/) &&
        hold.actual_ticks.nil? && hold.settled_at.nil? &&
        hold.reserved_ticks == PostgresUsageLedger::REQUEST_TICKS &&
        hold.allocated_ticks == hold.reserved_ticks
    end

    private_class_method :exact_identity?

    def observe_next!(actor:, room:)
      observe_attributed!(actor: actor, room: room, intent: false)
    end

    # Read-only rehearsal after durable TEST intent, never an authorization.
    def observe_next_intent!(actor:, room:)
      observe_attributed!(actor: actor, room: room, intent: true)
    end

    private def observe_attributed!(actor:, room:, intent:)
      return blocked(:runtime_unavailable) unless self.class.test_database?
      return blocked(:permission_required) unless actor.is_a?(User) && actor.persisted? &&
        room.is_a?(Room) && room.persisted?
      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          next blocked(:permission_required) unless current&.direct_message? && current.accessible_to?(actor)
          next blocked(:permission_required) unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          args = {actor: actor, room: current}
          journal = DialogueSimulationJournal.new
          next blocked(:awaiting_review) if journal.observe_pending_product_result!(**args)
          observer = DialogueEvidenceObservation.new
          select_evidence = -> { intent ? observer.observe_next_intended_product!(**args) :
            observer.observe_next_claimed_product!(**args) }
          evidence = select_evidence.call
          next blocked(:no_checked_candidate) unless evidence
          run = AiDialogueSimulation.find_by!(id: evidence.run_id)
          policy = run.ai_dialogue_policy_revision
          hold = AiUsageReservation.find_by(dialogue_simulation_id: run.id)
          exact = intent ? self.class.exact_intent_hold?(hold, **args, policy: policy, run: run) :
            self.class.exact_hold?(hold, **args, policy: policy, run: run)
          next blocked(:claim_changed) unless exact && hold.product_evidence_fingerprint == evidence.fingerprint
          next blocked(:awaiting_review) if journal.observe_pending_product_result!(**args)
          next blocked(:evidence_changed) unless select_evidence.call == evidence
          Snapshot.new(status: intent ? :test_intent_observed : :claim_observed,
            reason: intent ? :synthetic_intent_only : :dispatch_unproven, run_id: run.id,
            revision: policy.revision, sequence: evidence.sequence, reservation_id: hold.id,
            attempt_fingerprint: hold.operation_fingerprint.dup.freeze,
            evidence_fingerprint: evidence.fingerprint).freeze
        end
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection, ActiveRecord::RecordNotFound
      blocked(:claim_or_permission_unavailable)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid, Errors::BudgetExceeded
      blocked(:usage_unavailable)
    end

    private

    def blocked(reason)
      Snapshot.new(status: :blocked, reason: reason).freeze
    end
  end
end
