# frozen_string_literal: true

require "digest"
require "json"

module AiWorkspace
  # P1-A2b: immutable accounting identity, not a dispatch credential.
  # The caller must rederive the current grant and source under writer locks.
  class DialogueLiveClaimBinding
    def self.fingerprint(run:, grant:)
      return unless grant[:status] == :current && grant[:paid_period_id].is_a?(Integer) && grant[:paid_period_id].positive? &&
        grant[:fingerprint]&.match?(/\A[0-9a-f]{64}\z/) &&
        grant[:policy_revision] == run.ai_dialogue_policy_revision.revision &&
        grant[:activation_event_id] == run.activation_event_id &&
        run.ai_dialogue_policy_revision.pilot_live?

      Digest::SHA256.hexdigest(JSON.generate(["dialogue-live-claim-v1", run.id,
        run.ai_dialogue_policy_revision_id, run.source_message_id, run.source_version,
        run.consent_event_id, run.activation_event_id, run.script_sha256, run.machine_version,
        grant[:event_id], grant[:fingerprint], grant[:paid_period_id], DialogueRuntimeLimits::PURPOSE]))
    end

    def self.request_id(fingerprint)
      key = fingerprint[0, 32]
      [key[0, 8], key[8, 4], key[12, 4], key[16, 4], key[20, 12]].join("-")
    end

    def self.source_after_grant?(run:, grant:)
      event = AiDialoguePaidGrantEvent.find_by(id: grant[:event_id], granted: true,
        origin: DialogueLivePaidGrant::ORIGIN, ai_dialogue_policy_revision_id: run.ai_dialogue_policy_revision_id,
        activation_event_id: run.activation_event_id)
      source_time = Message.where(room_id: run.ai_dialogue_policy_revision.room_id,
        id: run.source_message_id).pick(:created_at)
      event && source_time && source_time > event.created_at
    end

    def self.exact_hold?(hold, **identity)
      exact_identity?(hold, **identity) && reserved_allocation?(hold) && hold.state == "reserved" && hold.uncertain_at.nil? &&
        (!hold.has_attribute?(:live_dispatch_intent_at) || hold.live_dispatch_intent_at.nil?)
    end

    # Observational identity only, never permission to retry a persisted
    # intent. A separate in-process commit winner is the only dispatch path.
    def self.exact_intent_hold?(hold, **identity)
      exact_identity?(hold, **identity) && reserved_allocation?(hold) &&
        hold.state == "uncertain" && exact_intent?(hold)
    end

    # Delivery observation is separate from reservation or dispatch. Only
    # the exact native, scoped, retention-enabled, non-overage settlement
    # can even be considered; no result of this check grants Send.
    def self.exact_settled_hold?(hold, **identity)
      exact_identity?(hold, **identity) && hold.state == "settled" && exact_intent?(hold) &&
        hold.live_response_origin == "http_observed" && hold.live_response_status == "structure_observed" &&
        hold.live_response_retention == "enabled" &&
        hold.live_response_cost_ticks&.between?(1, hold.reserved_ticks) &&
        hold.actual_ticks == hold.live_response_cost_ticks && hold.allocated_ticks == hold.actual_ticks &&
        hold.settled_at.present? && hold.live_response_observed_at.present? &&
        hold.settled_at >= hold.live_response_observed_at &&
        hold.live_structured_response_hmac&.match?(/\A[0-9a-f]{64}\z/) &&
        DialoguePaidRequestBinding.live_response_observation_integrity_valid?(hold, require_scope: true)
    end

    def self.exact_intent?(hold)
      hold.has_attribute?(:live_dispatch_intent_at) && hold.live_dispatch_intent_at.present? &&
        hold.live_dispatch_intent_at == hold.uncertain_at && hold.live_dispatch_intent_at >= hold.created_at &&
        hold.live_dispatch_request_hmac&.match?(/\A[0-9a-f]{64}\z/) &&
        hold.live_dispatch_evidence_fingerprint&.match?(/\A[0-9a-f]{64}\z/)
    end

    def self.reserved_allocation?(hold)
      hold.allocated_ticks == hold.reserved_ticks && hold.actual_ticks.nil? && hold.settled_at.nil?
    end

    def self.exact_identity?(hold, actor:, room:, run:, grant:)
      expected = fingerprint(run: run, grant: grant)
      expected && hold && hold.user_id == actor.id && hold.room_id == room.id &&
        hold.dialogue_simulation_id == run.id && hold.live_paid_grant_event_id == grant[:event_id] &&
        hold.paid_period_id.present? && hold.paid_period_id == grant[:paid_period_id] &&
        hold.operation_fingerprint == expected &&
        hold.request_key_hash == Digest::SHA256.hexdigest("#{actor.id}:#{request_id(expected)}") &&
        hold.purpose == DialogueRuntimeLimits::PURPOSE &&
        hold.reserved_ticks == PostgresUsageLedger::REQUEST_TICKS &&
        hold.product_evidence_fingerprint.nil? && hold.product_test_dispatch_intent_at.nil?
    end
    private_class_method :exact_identity?, :exact_intent?, :reserved_allocation?
  end
end
