# frozen_string_literal: true

require "digest"
require "json"

module AiWorkspace
  # C2-READY-04b.6c.1: product Suggest attempt observation, never a
  # reservation or dispatch permit. The oldest checked journal and its
  # canonical evidence are selected by the server, not a client run ID.
  class DialogueProductAttemptReadiness
    VERSION = 1
    PURPOSE = DialogueRuntimeLimits::PURPOSE
    Observation = Struct.new(:status, :reason, :run_id, :revision, :sequence,
      :attempt_fingerprint, :evidence_fingerprint, :purpose, :reservation_ticks, keyword_init: true) do
      def paid_authorized? = false
      def send_authorized? = false
    end

    def self.fingerprint_for(actor:, room:, policy:, run:)
      Digest::SHA256.hexdigest(JSON.generate([
        "turbo_chat.dialogue_product_attempt", VERSION, actor.id, room.id,
        policy.id, run.id, run.source_message_id, run.source_version,
        run.consent_event_id, run.activation_event_id, run.script_sha256, PURPOSE
      ])).freeze
    end

    def observe_next!(actor:, room:)
      return blocked(:runtime_unavailable) unless Rails.env.test? || Rails.env.development?
      return blocked(:permission_required) unless actor.is_a?(User) && actor.persisted? &&
        room.is_a?(Room) && room.persisted?

      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          next blocked(:permission_required) unless current&.direct_message? && current.accessible_to?(actor)
          # Acquire the canonical accounting user lock before any journal
          # dependency acquires FOR SHARE on this same row.
          next blocked(:permission_required) unless User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)

          args = {actor: actor, room: current}
          journal = DialogueSimulationJournal.new
          next blocked(:awaiting_review) if journal.observe_pending_product_result!(**args)

          observer = DialogueEvidenceObservation.new
          evidence = observer.observe_next_product!(**args)
          next blocked(:no_checked_candidate) unless evidence
          run = AiDialogueSimulation.find_by!(id: evidence.run_id)
          policy = run.ai_dialogue_policy_revision
          next blocked(:evidence_changed) unless policy.product_setup? && policy.mode == "suggest" &&
            policy.user_id == actor.id && policy.room_id == current.id &&
            policy.revision == evidence.policy_revision && run.activation_event_id.present? &&
            run.source_message_id == evidence.source_message_id

          # A single durable attempt identity per accepted product run.
          # Separate domain from the offline claim and from the mutable
          # evidence fingerprint: an edited source never earns a retry key.
          fingerprint = self.class.fingerprint_for(actor: actor, room: current, policy: policy, run: run)

          next blocked(:already_attributed) if attributed?(run, actor, fingerprint)
          # Existing product financial gate uses the same dialogue and
          # shared PostgreSQL quotas. This is read-only; no new budget.
          capacity = DialoguePolicyStore.new.observe_product_financial_readiness(**args)
          next blocked(:capacity_unavailable) unless capacity.status == :capacity_observed &&
            capacity.revision == policy.revision && capacity.mode == "suggest"

          # Keep exact evidence and result barrier through the same outer
          # lock scope. No claim may trust this object without rederiving.
          next blocked(:awaiting_review) if journal.observe_pending_product_result!(**args)
          observer.revalidate_next_product!(**args, snapshot: evidence)
          next blocked(:already_attributed) if attributed?(run, actor, fingerprint)

          Observation.new(status: :candidate_observed, reason: :atomic_claim_required,
            run_id: run.id, revision: policy.revision, sequence: evidence.sequence,
            attempt_fingerprint: fingerprint, evidence_fingerprint: evidence.fingerprint,
            purpose: PURPOSE, reservation_ticks: PostgresUsageLedger::REQUEST_TICKS).freeze
        end
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection, ActiveRecord::RecordNotFound
      blocked(:evidence_or_permission_unavailable)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid, Errors::BudgetExceeded
      blocked(:usage_unavailable)
    end

    def revalidate_next!(actor:, room:, observation:)
      raise Errors::InvalidSelection unless observation.instance_of?(Observation) &&
        observation.status == :candidate_observed
      fresh = observe_next!(actor: actor, room: room)
      raise Errors::InvalidSelection unless fresh == observation
      fresh
    end

    private

    def attributed?(run, actor, fingerprint)
      AiUsageReservation.exists?(dialogue_simulation_id: run.id) ||
        AiUsageReservation.exists?(user_id: actor.id, operation_fingerprint: fingerprint)
    end

    def blocked(reason)
      Observation.new(status: :blocked, reason: reason).freeze
    end
  end
end
