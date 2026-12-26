# frozen_string_literal: true

require "json"
require "openssl"

module AiWorkspace
  # C2-READY-04b.6c.3a.1: exact bounded wire identity for a future real
  # Suggest admission. The inputs are assertions, not proof of authority.
  # No grant is issued here; no database write, provider or Send is possible.
  class DialoguePaidRequestBinding
    VERSION = 1
    PURPOSE = DialogueRuntimeLimits::PURPOSE
    MAX_ID = 9_223_372_036_854_775_807
    SHA = /\A[0-9a-f]{64}\z/

    class UniqueObject < Hash
      def []=(key, value)
        raise Errors::InvalidSelection, "Duplicate provider request field." if key?(key)
        super
      end
    end
    private_constant :UniqueObject

    def self.build!(body:, actor_id:, room_id:, policy_id:, policy_revision:,
      activation_event_id:, run_id:, sequence:, attempt_fingerprint:, evidence_fingerprint:,
      owner_grant_fingerprint:, provider_profile_fingerprint:)
      ids = [actor_id, room_id, policy_id, policy_revision, activation_event_id, run_id, sequence]
      fingerprints = [attempt_fingerprint, evidence_fingerprint, owner_grant_fingerprint,
        provider_profile_fingerprint]
      invalid! unless ids.all? { |id| id.instance_of?(Integer) && id.between?(1, MAX_ID) } &&
        fingerprints.all? { |value| value.instance_of?(String) && SHA.match?(value) }
      invalid! unless body.instance_of?(String) && body.encoding == Encoding::UTF_8 &&
        body.valid_encoding? && body.bytesize.between?(1, ProviderRequestEnvelope::MAX_REQUEST_BYTES)
      wire = body.dup.freeze
      payload = JSON.parse(wire, max_nesting: 6, allow_nan: false, object_class: UniqueObject)
      invalid! unless exact_keys?(payload, %w[model input store tools max_output_tokens reasoning]) &&
        payload["model"] == Providers::XaiResponses::MODEL &&
        exact_keys?(payload["reasoning"], %w[effort]) && payload["reasoning"]["effort"] == "none" &&
        payload["input"].is_a?(Array) &&
        payload["input"].all? { |item| exact_keys?(item, %w[role content]) }
      envelope = ProviderRequestEnvelope.inspect!(body: wire, expected_model: Providers::XaiResponses::MODEL)
      reserve = envelope.fetch(:reserved_ticks)
      identity = ["turbo_chat.dialogue_paid_request", VERSION, PURPOSE, ids, fingerprints,
        Providers::XaiResponses::MODEL, ProviderRequestEnvelope::VERSION, reserve, wire]
      key = Rails.application.key_generator.generate_key("ai-dialogue-paid-request-binding-v1", 32)
      digest = OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(identity)).freeze
      {
        version: VERSION, purpose: PURPOSE, model: Providers::XaiResponses::MODEL,
        request_hmac: digest, request_bytes: envelope.fetch(:request_bytes),
        max_output_tokens: envelope.fetch(:max_output_tokens), reserved_ticks: reserve,
        pricing_verified: false, tokenization_verified: false,
        paid_authorized: false, send_authorized: false
      }.freeze
    rescue JSON::ParserError, EncodingError, ArgumentError, TypeError
      invalid!
    end

    # Offline budget scenario for this exact strict wire and scope. Public
    # pricing documents a separate USD 0.05 pre-generation rejection fee.
    # Reserve it additively as a conservative scenario, not a claim that
    # the provider charges both on a single response. No cache discounts,
    # account quote, tokenizer authority or live admission.
    PUBLISHED_REJECTION_FEE_TICKS = 500_000_000

    def self.cost_scenario!(body:, body_sha256:, content_tokens:, framing_tokens:, **scope)
      invalid! unless body.instance_of?(String)
      wire = body.dup.freeze
      binding = build!(body: wire, **scope)
      scenario = ProviderRequestEnvelope.capacity_scenario!(body: wire,
        expected_model: Providers::XaiResponses::MODEL, body_sha256: body_sha256,
        content_tokens: content_tokens, framing_tokens: framing_tokens)
      token_cost = scenario.fetch(:illustrative_cost_ticks)
      cost = token_cost + PUBLISHED_REJECTION_FEE_TICKS if token_cost
      reserve = binding.fetch(:reserved_ticks)
      # Domain separate this supplied-count estimate from the wire identity.
      # A digest is never evidence that a provider/tokenizer supplied counts.
      identity = ["turbo_chat.dialogue_paid_cost_scenario", 1,
        binding.fetch(:request_hmac), content_tokens, framing_tokens,
        PublishedXaiTariff::PROFILE, PUBLISHED_REJECTION_FEE_TICKS]
      key = Rails.application.key_generator.generate_key("ai-dialogue-paid-cost-scenario-v1", 32)
      binding.merge(
        scenario_hmac: OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(identity)).freeze,
        supplied_total_input_tokens: scenario.fetch(:supplied_total_input_tokens),
        token_cost_ticks_scenario: token_cost,
        rejection_fee_allowance_ticks: PUBLISHED_REJECTION_FEE_TICKS,
        total_cost_ticks_scenario: cost,
        reservation_headroom_ticks_scenario: (reserve - cost if cost),
        fits_model_window_scenario: scenario.fetch(:fits_model_window_scenario),
        fits_reservation_scenario: !cost.nil? && cost <= reserve
      ).freeze
    end

    # Post-response accounting boundary for future dialogue dispatch. A typed
    # adapter Result and matching wire identity are NOT provider provenance
    # or settlement evidence. No ledger mutation, refund, retry or Send.
    # Every rejection must retain the existing uncertain hold.
    def self.observe_response_usage!(body:, expected_request_hmac:, result:, **scope)
      binding = build!(body: body, **scope)
      invalid! unless expected_request_hmac.instance_of?(String) && SHA.match?(expected_request_hmac) &&
        ActiveSupport::SecurityUtils.secure_compare(binding.fetch(:request_hmac), expected_request_hmac)
      invalid! unless result.instance_of?(Providers::XaiResponses::Result)
      model, input, output, cost = result.model, result.input_tokens,
        result.output_tokens, result.cost_in_usd_ticks
      invalid! unless model == binding.fetch(:model) &&
        [input, output, cost].all? { |value| value.instance_of?(Integer) && value.between?(0, MAX_ID) } &&
        input.positive? && output.positive?
      reason = if output > binding.fetch(:max_output_tokens)
        :reported_output_exceeds_request
      elsif cost > binding.fetch(:reserved_ticks)
        :reported_cost_exceeds_reservation
      end
      {
        status: reason ? :quarantine : :within_reported_bounds, reason: reason,
        request_hmac: binding.fetch(:request_hmac), reported_input_tokens: input,
        reported_output_tokens: output, reported_cost_ticks: cost,
        reserved_ticks: binding.fetch(:reserved_ticks),
        provider_provenance_verified: false, billing_verified: false,
        settlement_authorized: false, retry_authorized: false,
        paid_authorized: false, send_authorized: false
      }.freeze
    end

    # Combine reported usage with the existing structured-output parser.
    # The HMAC binds adapter-normalized text (not raw HTTP bytes), usage
    # and supplied script/source identity. It proves neither provider
    # provenance nor current authority. Do not expose or settle this result.
    def self.observe_structured_response!(body:, expected_request_hmac:, result:, script:, source_message_id:, **scope)
      invalid! unless result.instance_of?(Providers::XaiResponses::Result)
      snapshot = result.dup
      usage = observe_response_usage!(body: body, expected_request_hmac: expected_request_hmac,
        result: snapshot, **scope)
      denied = {structure_matches_supplied_scope: false, result_access_authorized: false,
        facts_verified: false, response_hmac: nil}
      return usage.merge(denied).freeze unless usage.fetch(:status) == :within_reported_bounds
      invalid! unless script.instance_of?(DialogueScript) &&
        source_message_id.instance_of?(Integer) && source_message_id.between?(1, MAX_ID)
      raw = snapshot.text
      begin
        invalid! unless raw.instance_of?(String) && raw.bytesize.between?(1, DialogueStructuredOutput::MAX_BYTES)
        normalized = raw.dup.freeze
        DialogueStructuredOutput.new.inspect_untrusted!(body: normalized, script: script,
          source_message_id: source_message_id)
      rescue Errors::InvalidSelection
        return usage.merge(denied, status: :quarantine, reason: :invalid_structured_output).freeze
      end
      identity = ["turbo_chat.dialogue_structured_response", 1, usage.fetch(:request_hmac),
        script.sha256, source_message_id, usage.fetch(:reported_input_tokens),
        usage.fetch(:reported_output_tokens), usage.fetch(:reported_cost_ticks), normalized]
      key = Rails.application.key_generator.generate_key("ai-dialogue-structured-response-v1", 32)
      usage.merge(denied, status: :structure_observed, structure_matches_supplied_scope: true,
        response_hmac: OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(identity)).freeze).freeze
    end

    # Only the live adapter sets this narrow metadata shape. A typed result
    # or an HTTP label is still not independent provider/billing evidence.
    # Its content is safe to retain on the existing uncertain allocation.
    def self.observe_live_response!(prepared:, result:)
      invalid! unless prepared.instance_of?(DialogueLiveRequestBinding::Prepared) &&
        result.instance_of?(Providers::XaiResponses::Result)
      transport = result.request_metadata
      invalid! unless transport.instance_of?(Hash)
      fields = %i[live_response_origin provider_response_id_hmac]
      if transport[:live_response_origin] == "http_observed"
        invalid! unless result.frozen? && transport.frozen? && transport[:tls_evidence].frozen?
        fields << :tls_evidence
        invalid! unless Providers::XaiResponses.live_evidence_valid?(prepared: prepared, result: result)
      end
      invalid! unless transport.size == fields.size && fields.all? { |field| transport.key?(field) } &&
        %w[fixture_transport http_observed].include?(transport[:live_response_origin]) &&
        (transport[:provider_response_id_hmac].nil? ||
          (transport[:provider_response_id_hmac].instance_of?(String) &&
            SHA.match?(transport[:provider_response_id_hmac])))
      observed = observe_structured_response!(body: prepared.body,
        expected_request_hmac: prepared.metadata.fetch(:request_hmac), result: result,
        script: prepared.script, source_message_id: prepared.source_message_id, **prepared.scope)
      if transport.key?(:tls_evidence)
        observed = observed.merge(tls_evidence: transport.fetch(:tls_evidence),
          response_retention: transport.fetch(:tls_evidence).fetch(:retention))
      end
      observed.merge(live_response_origin: transport.fetch(:live_response_origin),
        provider_response_id_hmac: transport.fetch(:provider_response_id_hmac)).freeze
    end

    # Durable storage integrity only, not proof of an external account
    # charge. The canonical digest can be rechecked after process restart.
    def self.live_response_observation_hmac(row, legacy: false)
      invalid! unless row.instance_of?(AiUsageReservation) && row.id &&
        row.live_dispatch_request_hmac&.match?(SHA) && row.live_response_observed_at
      identity = ["turbo_chat.dialogue_live_response_observation", 1, row.id,
        row.live_dispatch_request_hmac, row.live_response_observed_at.utc.iso8601(6),
        row.live_response_origin, row.live_response_status, row.live_provider_response_id_hmac,
        row.live_structured_response_hmac, row.live_response_input_tokens,
        row.live_response_output_tokens, row.live_response_cost_ticks]
      if row.has_attribute?(:live_tls_exchange_hmac)
        evidence = [row.live_tls_peer_sha256, row.live_tls_body_hmac, row.live_tls_exchange_hmac]
        unless evidence.all?(&:nil?)
          invalid! unless row.live_response_origin == "http_observed" &&
            row.live_provider_response_id_hmac&.match?(SHA) && evidence.all? { |value| value&.match?(SHA) }
          identity[1] = 2
          identity.concat(evidence)
          unless legacy
            identity[1] = 3
            identity.concat([row.user_id, row.room_id, row.dialogue_simulation_id, row.live_paid_grant_event_id,
              row.purpose, row.operation_fingerprint, row.live_dispatch_evidence_fingerprint,
              row.live_dispatch_intent_at.utc.iso8601(6), row.request_key_hash, row.reserved_ticks,
              row.day_utc.iso8601, row.month_utc.iso8601])
            if row.has_attribute?(:live_response_retention) && !row.live_response_retention.nil?
              invalid! unless Providers::XaiResponses::RETENTION_STATES.include?(row.live_response_retention)
              identity[1] = 4
              identity << row.live_response_retention
            end
          end
        end
      end
      key = Rails.application.key_generator.generate_key("ai-dialogue-live-response-observation-v1", 32)
      OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(identity)).freeze
    end

    def self.live_response_observation_integrity_valid?(row, require_scope: false)
      return false unless row.instance_of?(AiUsageReservation) && row.has_attribute?(:live_response_receipt_hmac) &&
        row.live_response_receipt_hmac&.match?(SHA)
      native = row.has_attribute?(:live_tls_exchange_hmac) && row.live_tls_exchange_hmac.present?
      return false if require_scope && !native
      return true if ActiveSupport::SecurityUtils.secure_compare(
        row.live_response_receipt_hmac, live_response_observation_hmac(row))
      return false if row.has_attribute?(:live_response_retention) && !row.live_response_retention.nil?
      !require_scope && native && ActiveSupport::SecurityUtils.secure_compare(
        row.live_response_receipt_hmac, live_response_observation_hmac(row, legacy: true))
    rescue Errors::InvalidSelection
      false
    end

    def self.exact_keys?(value, keys)
      value.is_a?(Hash) && value.keys.sort == keys.sort
    end
    private_class_method :exact_keys?

    def self.invalid!
      raise Errors::InvalidSelection, "Invalid bounded dialogue paid request."
    end
    private_class_method :invalid!
  end
end
