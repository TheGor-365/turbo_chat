# frozen_string_literal: true

require "digest"
require "json"
require "openssl"

module AiWorkspace
  # P1-A2a. Explicit owner budget decision for one reviewed pilot revision.
  # Not an execution permit: the claim/ledger and dispatch gates must still
  # rederive all authority. No controller, worker, provider or Send caller.
  class DialogueLivePaidGrant
    ORIGIN = "live_pilot"
    Conflict = DialoguePolicyStore::Conflict

    def grant!(actor:, room:, expected_revision:, expected_activation_event_id:,
        expected_profile_fingerprint:, expected_event_id:, max_total_ticks:,
        max_request_ticks:, max_turns:, expires_at:, confirmed:)
      invalid! unless confirmed.equal?(true) && positive?(expected_revision) &&
        positive?(expected_activation_event_id) && expected_event_id.nil? &&
        expected_profile_fingerprint.is_a?(String) &&
        expected_profile_fingerprint.match?(/\A[0-9a-f]{64}\z/)

      with_room(actor, room) do |current|
        scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
        policy = latest_policy(actor, current)
        raise Conflict unless live_policy?(policy, scope) && policy.revision == expected_revision
        # One decision per revision for the closed pilot. Expiry, pause or
        # revocation cannot be used to refresh a budget on the same revision.
        raise Conflict if latest_event(policy)
        raise Errors::ConsentRequired unless armed?(actor, current, policy, expected_activation_event_id)

        profile = current_profile
        raise Errors::ConsentRequired unless profile&.profile_fingerprint == expected_profile_fingerprint
        now = Time.current
        invalid! unless valid_bounds?(policy, max_total_ticks, max_request_ticks, max_turns) &&
          expires_at.is_a?(Time) && expires_at > now && expires_at <= now + policy.max_duration_seconds &&
          expires_at <= profile.expires_at

        period = DialoguePaidPeriod.current(actor: actor, room: current, scope: scope, now: now)
        raise Errors::ConsentRequired unless period && expires_at <= period.expires_at &&
          max_total_ticks <= period.max_total_ticks && max_turns <= period.max_turns

        event = AiDialoguePaidGrantEvent.create!(ai_dialogue_policy_revision: policy,
          activation_event_id: expected_activation_event_id, origin: ORIGIN, granted: true, paid_period_id: period.id,
          provider_model: Providers::XaiResponses::MODEL, purpose: DialogueRuntimeLimits::PURPOSE,
          profile_fingerprint: profile.profile_fingerprint, max_total_ticks: max_total_ticks,
          max_request_ticks: max_request_ticks, max_turns: max_turns, expires_at: expires_at)
        raise Conflict unless armed?(actor, current, policy, expected_activation_event_id) &&
          live_policy?(policy, DialoguePilotScope.current) &&
          current_profile&.profile_fingerprint == event.profile_fingerprint &&
          event.expires_at > Time.current && period.current_at?(Time.current.utc)
        snapshot(:recorded, event.reload)
      end
    end

    # Exact historical owner may withdraw their decision even with the
    # allowlist disabled, profile expired, or a newer policy published.
    # This never releases a hold or asserts a provider did not charge.
    def revoke!(actor:, room:, expected_event_id:, confirmed:)
      invalid! unless confirmed.equal?(true) && positive?(expected_event_id)
      with_room(actor, room) do |current|
        previous = AiDialoguePaidGrantEvent.find_by(id: expected_event_id)
        policy = previous&.ai_dialogue_policy_revision
        raise Errors::Unauthorized unless policy && policy.user_id == actor.id && policy.room_id == current.id
        raise Conflict unless policy.pilot_live? && previous.origin == ORIGIN &&
          previous.granted? && latest_event(policy)&.id == previous.id
        attributes = previous.attributes.slice("ai_dialogue_policy_revision_id", "activation_event_id",
          "origin", "provider_model", "purpose", "profile_fingerprint",
          "max_total_ticks", "max_request_ticks", "max_turns", "expires_at", "paid_period_id")
        event = AiDialoguePaidGrantEvent.create!(attributes.merge(previous_event_id: previous.id, granted: false))
        snapshot(:revoked, event.reload)
      end
    end

    def observe(actor:, room:)
      with_room(actor, room) do |current|
        scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
        policy = latest_policy(actor, current)
        next snapshot(:not_recorded) unless live_policy?(policy, scope)
        event = latest_event(policy)
        next snapshot(:not_recorded) unless event&.origin == ORIGIN
        next snapshot(:revoked, event) unless event.granted?
        next snapshot(:expired, event) unless event.expires_at > Time.current
        next snapshot(:stale, event) unless event.previous_event_id.nil? &&
          event.provider_model == Providers::XaiResponses::MODEL &&
          event.purpose == DialogueRuntimeLimits::PURPOSE &&
          valid_bounds?(policy, event.max_total_ticks, event.max_request_ticks, event.max_turns) &&
          armed?(actor, current, policy, event.activation_event_id)
        period = DialoguePaidPeriod.current(actor: actor, room: current, scope: scope)
        next snapshot(:period_unavailable, event) unless period && event.paid_period_id == period.id &&
          event.created_at >= period.starts_at && event.expires_at <= period.expires_at &&
          event.max_total_ticks <= period.max_total_ticks && event.max_turns <= period.max_turns
        profile = current_profile
        next snapshot(:profile_unavailable, event) unless profile&.profile_fingerprint == event.profile_fingerprint &&
          event.expires_at <= profile.expires_at
        snapshot(:current, event)
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection,
      ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      snapshot(:unavailable)
    end

    private

    def with_room(actor, room)
      raise Errors::Unauthorized unless Rails.env.production? &&
        actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          raise Errors::Unauthorized unless current&.direct_message? &&
            User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          yield current
        end
      end
    end

    def latest_policy(actor, room)
      AiDialoguePolicyRevision.where(user: actor, room: room).order(revision: :desc).first
    end

    def live_policy?(policy, scope)
      scope && policy&.pilot_live? && policy.mode == "auto_limited" &&
        [policy.room_id, policy.user_id, policy.peer_id] == [scope.room_id, scope.owner_id, scope.customer_id] &&
        policy.snapshot.configuration&.pilot_scope_fingerprint == scope.fingerprint
    end

    def latest_event(policy)
      AiDialoguePaidGrantEvent.where(ai_dialogue_policy_revision: policy).order(id: :desc).first
    end

    def armed?(actor, room, policy, event_id)
      activation = DialoguePolicyStore.new.observe_pilot_intake_activation(actor: actor, room: room)
      activation.status == :armed && activation.revision == policy.revision &&
        activation.activation_event_id == event_id
    end

    def current_profile
      observed = DialogueProviderProfileStore.new.observe_current
      return unless observed[:status] == :verified && observed[:provider_identity_verified] &&
        observed[:model_access_verified]
      row = AiDialogueProviderProfile.find_by(id: observed[:profile_id], verification_origin: "live_api",
        provider: "xai", model: Providers::XaiResponses::MODEL, profile_fingerprint: observed[:profile_fingerprint])
      now = Time.current
      row if row&.integrity_valid? && row.verified_at <= now && row.expires_at > now
    end

    def valid_bounds?(policy, total, request, turns)
      positive?(total) && request.instance_of?(Integer) && request == PostgresUsageLedger::REQUEST_TICKS &&
        total.between?(request, policy.max_spend_ticks) && positive?(turns) &&
        turns <= policy.max_turns && turns <= total / request
    end

    def snapshot(status, event = nil)
      result = {status: status, paid_authorized: false, send_authorized: false}
      if event
        row = event.ai_dialogue_policy_revision
        identity = [ORIGIN, event.id, row.user_id, row.room_id, row.id, row.revision,
          event.activation_event_id, event.previous_event_id, event.granted, event.provider_model,
          event.purpose, event.profile_fingerprint, event.max_total_ticks, event.max_request_ticks,
          event.max_turns, event.expires_at.utc.iso8601(6), event.paid_period_id]
        key = Rails.application.key_generator.generate_key("ai-dialogue-live-paid-grant-v1", 32)
        result.merge!(event_id: event.id, paid_period_id: event.paid_period_id, fingerprint: OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(identity)).freeze,
          policy_revision: row.revision, activation_event_id: event.activation_event_id,
          profile_fingerprint: event.profile_fingerprint, max_total_ticks: event.max_total_ticks,
          max_request_ticks: event.max_request_ticks, max_turns: event.max_turns, expires_at: event.expires_at)
      end
      result.freeze
    end

    def positive?(value)
      value.instance_of?(Integer) && value.between?(1, DialoguePaidRequestBinding::MAX_ID)
    end

    def invalid!
      raise Errors::InvalidSelection, "Invalid live pilot paid grant."
    end
  end
end
