# frozen_string_literal: true

require "digest"
require "json"
require "openssl"

module AiWorkspace
  # 04b.6c.3a.2a: durable owner-decision rehearsal, NOT live authorization.
  # No HTTP/job caller. Its test database gate and origin remain strict.
  # Never use this record or fingerprint as verified account/paid authority.
  class DialoguePaidGrantRehearsal
    ORIGIN = "test_rehearsal"
    PROFILE = Digest::SHA256.hexdigest("turbo_chat.dialogue.unverified_test_profile.v1").freeze
    Conflict = DialoguePolicyStore::Conflict

    def grant!(actor:, room:, expected_revision:, expected_activation_event_id:,
        expected_event_id:, max_total_ticks:, max_request_ticks:, max_turns:, expires_at:, confirmed:)
      invalid! unless confirmed.equal?(true) && positive?(expected_revision) &&
        positive?(expected_activation_event_id) &&
        (expected_event_id.nil? || positive?(expected_event_id))
      with_scope(actor, room) do |current|
        policy = latest_policy(actor, current)
        raise Conflict unless policy&.product_setup? && !policy.pilot_live? && policy.mode == "suggest" &&
          policy.revision == expected_revision
        previous = latest_event(policy)
        raise Conflict unless previous&.id == expected_event_id
        activation = current_activation(actor, current)
        raise Errors::ConsentRequired unless activation.status == :armed &&
          activation.revision == policy.revision &&
          activation.activation_event_id == expected_activation_event_id
        now = Time.current
        invalid! unless positive?(max_total_ticks) && positive?(max_request_ticks) &&
          max_request_ticks == PostgresUsageLedger::REQUEST_TICKS &&
          max_total_ticks.between?(max_request_ticks, policy.max_spend_ticks) &&
          positive?(max_turns) && max_turns <= policy.max_turns &&
          expires_at.is_a?(Time) && expires_at > now &&
          expires_at <= now + policy.max_duration_seconds
        if previous&.granted? && previous.expires_at > now &&
            previous.activation_event_id == expected_activation_event_id
          raise Conflict
        end
        event = AiDialoguePaidGrantEvent.create!(ai_dialogue_policy_revision: policy,
          activation_event_id: expected_activation_event_id, previous_event_id: previous&.id,
          origin: ORIGIN, granted: true, provider_model: Providers::XaiResponses::MODEL,
          purpose: DialogueRuntimeLimits::PURPOSE, profile_fingerprint: PROFILE,
          max_total_ticks: max_total_ticks, max_request_ticks: max_request_ticks,
          max_turns: max_turns, expires_at: expires_at)
        snapshot(:rehearsal_recorded, event.reload)
      end
    end

    # Revocation does not depend on current activation/goal/peer consent.
    # It still requires the exact own latest event and a fresh explicit act.
    def revoke!(actor:, room:, expected_event_id:, confirmed:)
      invalid! unless confirmed.equal?(true) && positive?(expected_event_id)
      with_scope(actor, room) do |current|
        previous = AiDialoguePaidGrantEvent.find_by(id: expected_event_id)
        policy = previous&.ai_dialogue_policy_revision
        raise Errors::Unauthorized unless policy && policy.user_id == actor.id && policy.room_id == current.id
        raise Conflict unless previous.granted? && previous.origin == ORIGIN &&
          latest_event(policy)&.id == previous.id
        attributes = previous.attributes.slice("ai_dialogue_policy_revision_id", "activation_event_id",
          "origin", "provider_model", "purpose", "profile_fingerprint",
          "max_total_ticks", "max_request_ticks", "max_turns", "expires_at")
        event = AiDialoguePaidGrantEvent.create!(attributes.merge(previous_event_id: previous.id, granted: false))
        snapshot(:rehearsal_revoked, event.reload)
      end
    end

    def observe(actor:, room:)
      with_scope(actor, room) do |current|
        policy = latest_policy(actor, current)
        next snapshot(:not_recorded) unless policy&.product_setup? && !policy.pilot_live? && policy.mode == "suggest"
        event = latest_event(policy)
        next snapshot(:not_recorded) unless event&.origin == ORIGIN
        next snapshot(:rehearsal_revoked) unless event.granted?
        next snapshot(:expired) unless event.expires_at > Time.current
        activation = current_activation(actor, current)
        next snapshot(:stale) unless activation.status == :armed &&
          activation.revision == policy.revision && activation.activation_event_id == event.activation_event_id &&
          event.origin == ORIGIN && event.profile_fingerprint == PROFILE
        snapshot(:rehearsal_current, event)
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection,
      ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      snapshot(:unavailable)
    end

    private

    def with_scope(actor, room)
      raise Errors::Unauthorized unless DialogueProductClaimObservation.test_database? &&
        actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor) &&
            User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          yield current
        end
      end
    end

    def current_activation(actor, room)
      DialoguePolicyStore.new.observe_product_intake_activation(actor: actor, room: room)
    end

    def latest_policy(actor, room)
      AiDialoguePolicyRevision.where(user: actor, room: room).order(revision: :desc).first
    end

    def latest_event(policy)
      AiDialoguePaidGrantEvent.where(ai_dialogue_policy_revision: policy).order(id: :desc).first
    end

    def snapshot(status, event = nil)
      result = {status: status, paid_authorized: false, send_authorized: false, pricing_verified: false}
      if event
        row = event.ai_dialogue_policy_revision
        identity = [ORIGIN, event.id, row.user_id, row.room_id, row.id, row.revision,
          event.activation_event_id, event.previous_event_id, event.granted, event.provider_model,
          event.purpose, event.profile_fingerprint, event.max_total_ticks, event.max_request_ticks,
          event.max_turns, event.expires_at.utc.iso8601(6)]
        key = Rails.application.key_generator.generate_key("ai-dialogue-paid-grant-rehearsal-v1", 32)
        result.merge!(event_id: event.id, fingerprint: OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(identity)).freeze)
      end
      result.freeze
    end

    def positive?(value)
      value.instance_of?(Integer) && value.between?(1, DialoguePaidRequestBinding::MAX_ID)
    end

    def invalid!
      raise Errors::InvalidSelection, "Invalid dialogue paid grant rehearsal."
    end
  end
end
