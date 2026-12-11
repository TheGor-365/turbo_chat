# frozen_string_literal: true

require "digest"
require "json"

module AiWorkspace
  # DIA3c.1: observational attribution for ONE offline automatic attempt.
  # No reservation, durable attempt, trusted fact, provider or Send permit.
  # The future atomic claim must rederive identity under all writer locks,
  # not accept this snapshot/fingerprint as a bearer credential.
  class DialogueAttemptReadiness
    VERSION = 1
    PURPOSE = DialogueRuntimeLimits::PURPOSE
    Result = Struct.new(:status, :reason, :fingerprint, :sequence, :purpose,
      :reservation_ticks, keyword_init: true) do
      def paid_authorized?
        false
      end

      def send_authorized?
        false
      end
    end

    def inspect_attempt(actor:, room:, id:, expected_revision:, expected_sequence:)
      inspect_identity(actor: actor, room: room, id: id, expected_revision: expected_revision,
        expected_sequence: expected_sequence, claimed: false)
    end

    # Observe an existing synthetic hold. A reserved state alone cannot
    # prove that an external request was never dispatched. No retry permit.
    def inspect_claim(actor:, room:, id:, expected_revision:, expected_sequence:)
      return blocked(:offline_scope_required) unless Rails.env.test?
      inspect_identity(actor: actor, room: room, id: id, expected_revision: expected_revision,
        expected_sequence: expected_sequence, claimed: true)
    end

    private

    def inspect_identity(actor:, room:, id:, expected_revision:, expected_sequence:, claimed:)
      scope = DialogueOfflineScope.current
      return blocked(:offline_scope_required) unless scope &&
        actor.is_a?(User) && actor.persisted? && scope.actor_id == actor.id &&
        room.is_a?(Room) && room.persisted? && scope.room_id == room.id
      identities = [id, expected_revision, expected_sequence]
      return blocked(:invalid_identity) unless identities.all? { |value| value.instance_of?(Integer) && value.positive? }

      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        return blocked(:permission_required) unless current&.direct_message? && current.accessible_to?(actor)

        current.with_lock do
          return blocked(:permission_required) unless current.direct_message? && current.accessible_to?(actor)
          policy_row = DialogueOfflineScope.current_policy(scope, actor, current)
          return blocked(:scope_changed) unless policy_row && policy_row.revision == expected_revision
          return blocked(:manual_review_required) if policy_row.mode == "suggest"

          snapshot = DialogueSimulationJournal.new.read(actor: actor, room: current, id: id)
          return blocked(:stale_sequence) unless snapshot.sequence == expected_sequence &&
            snapshot.policy_revision == expected_revision
          return blocked(:not_policy_checked) unless snapshot.state == :policy_checked

          run = AiDialogueSimulation.find_by(id: id, ai_dialogue_policy_revision_id: policy_row.id)
          return blocked(:scope_changed) unless run && run.consent_event_id == scope.consent_event_id
          source = current.messages.where(id: run.source_message_id).pick(:updated_at)
          return blocked(:source_changed) unless run.source_version.present? && source &&
            source.utc.iso8601(6) == run.source_version

          store = DialoguePolicyStore.new
          decision = if claimed
            store.observe_claim_dependencies(actor: actor, room: current,
              source_message_id: run.source_message_id, expected_revision: expected_revision)
          else
            store.check_current(actor: actor, room: current,
              source_message_id: run.source_message_id, expected_revision: expected_revision)
          end
          return blocked(decision.reason) unless decision.status == (claimed ? :observed : :dry_run_candidate)

          # Stable within the one accepted run; no body, prompt, fact values
          # or user supplied digest. Do not include time or mutable sequence
          # in the attempt key: a retry must not gain a different identity.
          fingerprint = Digest::SHA256.hexdigest(JSON.generate([
            "turbo_chat.dialogue_attempt", VERSION, actor.id, current.id,
            policy_row.id, expected_revision, run.id, run.source_message_id,
            run.source_version, run.consent_event_id, run.script_sha256, PURPOSE
          ]))
          if claimed
            return observe_hold(run, policy_row, current, actor, fingerprint, snapshot.sequence)
          end
          if AiUsageReservation.exists?(dialogue_simulation_id: run.id) ||
              AiUsageReservation.exists?(user_id: actor.id, operation_fingerprint: fingerprint)
            return blocked(:already_attributed)
          end

          Result.new(status: :offline_candidate, reason: :atomic_claim_required,
            fingerprint: fingerprint.freeze, sequence: snapshot.sequence, purpose: PURPOSE,
            reservation_ticks: PostgresUsageLedger::REQUEST_TICKS).freeze
        end
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      blocked(:permission_required)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      blocked(:usage_unavailable)
    end

    def observe_hold(run, policy_row, room, actor, fingerprint, sequence)
      row = AiUsageReservation.find_by(dialogue_simulation_id: run.id)
      return blocked(:claim_missing) unless row
      return blocked(:claim_identity_changed) unless row.user_id == actor.id &&
        row.room_id == room.id && row.purpose == PURPOSE && row.operation_fingerprint == fingerprint &&
        row.reserved_ticks == PostgresUsageLedger::REQUEST_TICKS
      return blocked(:billing_uncertain) if row.state == "uncertain"
      return blocked(:already_settled) if row.state == "settled"
      return blocked(:claim_identity_changed) unless row.state == "reserved" &&
        row.actual_ticks.nil? && row.allocated_ticks == row.reserved_ticks
      created = room.messages.where(id: run.source_message_id).pick(:created_at)
      return blocked(:event_expired) unless created &&
        Time.current - created < policy_row.max_duration_seconds
      # The existing hold is included in the policy budget, not charged
      # again. This remains observational; global quota/dispatch state,
      # external ambiguity and final Send authorization are separate.
      usage = AiUsageReservation.where(user_id: actor.id, room_id: room.id, purpose: PURPOSE)
      return blocked(:outstanding_usage) if usage.where.not(id: row.id)
        .where(state: %w[reserved uncertain]).exists?
      current_usage = usage.where("created_at >= ?", policy_row.enabled_at)
      return blocked(:turn_limit_reached) if current_usage.count > policy_row.max_turns
      return blocked(:spend_limit_reached) if current_usage.sum(:allocated_ticks) > policy_row.max_spend_ticks
      Result.new(status: :observed, reason: :dispatch_unproven,
        sequence: sequence, purpose: PURPOSE, reservation_ticks: row.reserved_ticks).freeze
    end

    def blocked(reason)
      Result.new(status: :blocked, reason: reason).freeze
    end
  end
end
