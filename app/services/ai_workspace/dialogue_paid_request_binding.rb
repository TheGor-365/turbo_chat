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
