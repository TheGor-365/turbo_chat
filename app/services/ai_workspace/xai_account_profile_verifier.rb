# frozen_string_literal: true

require "digest"
require "json"
require "net/http"
require "openssl"

module AiWorkspace
  # Verifies a server-held xAI API key using metadata-only GET endpoints.
  # No inference, billing mutation, tokenization, or user-supplied URL.
  # API reference: https://api.x.ai/api-docs/openapi.json
  class XaiAccountProfileVerifier
    HOST = "api.x.ai"
    MODEL = Providers::XaiResponses::MODEL
    API_KEY_PATH = "/v1/api-key"
    ME_PATH = "/v1/me"
    MODEL_PATH = "/v1/language-models/#{MODEL}".freeze
    RESPONSE_MAX_BYTES = 65_536
    PRICE_FIELDS = %w[
      prompt_text_token_price cached_prompt_text_token_price prompt_image_token_price
      completion_text_token_price search_price prompt_text_token_price_long_context
      cached_prompt_text_token_price_long_context completion_text_token_price_long_context
      long_context_threshold
    ].freeze

    Verification = Struct.new(
      :credential_fingerprint, :provider_api_key_id, :provider_user_id, :provider_team_id,
      :zdr_status, :api_key_acls, :model_catalog_id, :model_aliases, :model_fingerprint,
      :model_input_modalities, :model_output_modalities, :model_pricing,
      :model_catalog_fingerprint, :verified_at,
      keyword_init: true
    )

    class VerificationFailed < StandardError
      attr_reader :reason

      def initialize(reason)
        super("xAI account profile verification failed.")
        @reason = reason
      end
    end

    # xAI documents exact model ACLs in addition to the wildcard. A key
    # restricted to our configured model is sufficient; do not widen it.
    # Keep the existing endpoint wildcard contract until the exact Responses
    # endpoint ACL name has been independently verified.
    def self.permitted_acls?(acls)
      acls.is_a?(Array) && acls.all? { |acl| acl.is_a?(String) && acl.bytesize.between?(1, 256) } &&
        (acls.include?("api-key:model:*") || acls.include?("api-key:model:#{MODEL}")) &&
        acls.include?("api-key:endpoint:*")
    end

    def self.valid_api_key?(api_key)
      api_key.is_a?(String) && api_key.bytesize.between?(12, 512) &&
        api_key.match?(/\Axai-[\x21-\x7e]+\z/)
    end

    def self.credential_fingerprint(api_key)
      raise VerificationFailed, :invalid_credential unless valid_api_key?(api_key)
      key = Rails.application.key_generator.generate_key("turbo-chat-xai-credential-fingerprint-v1", 32)
      OpenSSL::HMAC.hexdigest("SHA256", key, api_key)
    end

    def self.model_catalog_fingerprint_for(model_catalog_id:, model_aliases:, model_fingerprint:,
        model_input_modalities:, model_output_modalities:, model_pricing:)
      pricing = PRICE_FIELDS.to_h { |field| [field, model_pricing.fetch(field)] }
      pricing["unit"] = "usd_cents_per_100m_tokens"
      identity = [model_catalog_id, model_aliases.uniq.sort, model_fingerprint,
        model_input_modalities.uniq.sort, model_output_modalities.uniq.sort, pricing]
      Digest::SHA256.hexdigest(JSON.generate(identity))
    end

    def self.profile_fingerprint_for(provider:, model:, verification_origin:,
        credential_fingerprint:, provider_api_key_id:, provider_user_id:, provider_team_id:,
        zdr_status:, api_key_acls:, model_catalog_fingerprint:, verified_at:, expires_at:)
      identity = ["turbo_chat.xai_provider_profile", 1, provider, model, verification_origin,
        credential_fingerprint, provider_api_key_id, provider_user_id, provider_team_id,
        zdr_status, api_key_acls.uniq.sort, model_catalog_fingerprint,
        verified_at.utc.iso8601(6), expires_at.utc.iso8601(6)]
      key = Rails.application.key_generator.generate_key("turbo-chat-xai-provider-profile-v1", 32)
      OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(identity))
    end

    def initialize(api_key:, transport: nil, clock: -> { Time.current.utc })
      @api_key = api_key
      @transport = transport
      @clock = clock
    end

    def verify!
      raise VerificationFailed, :invalid_credential unless self.class.valid_api_key?(@api_key)

      key_info = get_json(API_KEY_PATH)
      me = get_json(ME_PATH)
      account = validate_account!(key_info, me)
      model = select_model!(get_json(MODEL_PATH))
      now = @clock.call.utc
      credential_fingerprint = self.class.credential_fingerprint(@api_key)
      pricing = PRICE_FIELDS.to_h { |field| [field, model.fetch(field)] }
      pricing["unit"] = "usd_cents_per_100m_tokens"
      model_aliases = model.fetch("aliases").uniq.sort
      input_modalities = model.fetch("input_modalities").uniq.sort
      output_modalities = model.fetch("output_modalities").uniq.sort
      catalog_fingerprint = self.class.model_catalog_fingerprint_for(
        model_catalog_id: model.fetch("id"), model_aliases: model_aliases,
        model_fingerprint: model.fetch("fingerprint"), model_input_modalities: input_modalities,
        model_output_modalities: output_modalities, model_pricing: pricing)

      Verification.new(
        credential_fingerprint: credential_fingerprint.freeze,
        provider_api_key_id: account.fetch(:api_key_id).freeze,
        provider_user_id: account.fetch(:user_id).freeze,
        provider_team_id: account.fetch(:team_id).freeze,
        zdr_status: account.fetch(:zdr_status).freeze,
        api_key_acls: deep_freeze(account.fetch(:acls)),
        model_catalog_id: model.fetch("id").dup.freeze,
        model_aliases: deep_freeze(model_aliases),
        model_fingerprint: model.fetch("fingerprint").dup.freeze,
        model_input_modalities: deep_freeze(input_modalities),
        model_output_modalities: deep_freeze(output_modalities),
        model_pricing: deep_freeze(pricing),
        model_catalog_fingerprint: catalog_fingerprint.freeze,
        verified_at: now.freeze
      ).freeze
    rescue VerificationFailed
      raise
    rescue JSON::ParserError, EncodingError, ArgumentError, TypeError, KeyError
      raise VerificationFailed, :invalid_response
    rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, Timeout::Error,
        SocketError, OpenSSL::SSL::SSLError, SystemCallError, IOError,
        Net::HTTPBadResponse, Net::ProtocolError
      raise VerificationFailed, :provider_unavailable
    end

    private

    def get_json(path)
      request = Net::HTTP::Get.new(path)
      request["Authorization"] = "Bearer #{@api_key}"
      request["Accept"] = "application/json"
      response = @transport ? @transport.call(request) : perform_request(request)
      raise VerificationFailed, :model_unavailable if path == MODEL_PATH && response.respond_to?(:code) &&
        response.code.to_s == "404"
      raise VerificationFailed, :provider_rejected unless response.respond_to?(:code) &&
        response.code.to_s == "200"
      body = response.body
      utf8 = body.dup.force_encoding(Encoding::UTF_8) if body.is_a?(String)
      raise VerificationFailed, :invalid_response unless utf8 &&
        utf8.bytesize.between?(1, RESPONSE_MAX_BYTES) && utf8.valid_encoding?
      parsed = JSON.parse(utf8, max_nesting: 12, allow_nan: false)
      raise VerificationFailed, :invalid_response unless parsed.is_a?(Hash)
      parsed
    end

    def perform_request(request)
      # Explicit nil proxy disables ambient HTTP_PROXY/HTTPS_PROXY inheritance.
      http = Net::HTTP.new(HOST, 443, nil)
      http.use_ssl = true
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.open_timeout = 5
      http.read_timeout = 10
      http.write_timeout = 5
      http.max_retries = 0
      http.start { |client| client.request(request) }
    end

    def validate_account!(key_info, me)
      api_key_id = bounded_string(key_info["api_key_id"])
      user_id = bounded_string(key_info["user_id"])
      team_id = bounded_string(key_info["team_id"])
      acls = key_info["acls"]
      invalid!(:invalid_response) unless api_key_id && user_id && team_id
      invalid!(:invalid_response) unless acls.is_a?(Array) &&
        acls.all? { |acl| acl.is_a?(String) && acl.bytesize <= 256 }
      invalid!(:account_blocked) unless key_info["team_blocked"].equal?(false) &&
        key_info["api_key_blocked"].equal?(false) &&
        key_info["api_key_disabled"].equal?(false) &&
        me["team_blocked"].equal?(false)
      me_key = me["api_key"]
      invalid!(:account_mismatch) unless me_key.is_a?(Hash) &&
        me_key["api_key_id"] == api_key_id &&
        me_key["blocked"].equal?(false) && me_key["disabled"].equal?(false) &&
        me["user_id"] == user_id && me["team_id"] == team_id
      invalid!(:insufficient_permissions) unless self.class.permitted_acls?(acls)
      zdr = me["zdr_status"]
      invalid!(:invalid_response) unless %w[zdr no_zdr].include?(zdr)
      {api_key_id: api_key_id, user_id: user_id, team_id: team_id,
        zdr_status: zdr, acls: acls.uniq.sort.freeze}.freeze
    end

    def select_model!(model)
      invalid!(:model_unavailable) unless model.is_a?(Hash)
      aliases = model["aliases"]
      input = model["input_modalities"]
      output = model["output_modalities"]
      invalid!(:invalid_response) unless bounded_string(model["id"]) &&
        bounded_string(model["fingerprint"]) && model["owned_by"] == "xai" &&
        [aliases, input, output].all? { |value| value.is_a?(Array) &&
          value.all? { |item| item.is_a?(String) && item.present? && item.bytesize <= 128 } } &&
        input.include?("text") && output.include?("text")
      PRICE_FIELDS.each do |field|
        value = model[field]
        invalid!(:pricing_unavailable) unless value.instance_of?(Integer) && value.between?(0, 9_000_000_000_000_000)
      end
      model
    end

    def bounded_string(value)
      value if value.is_a?(String) && value.present? && value.bytesize <= 128
    end

    def invalid!(reason)
      raise VerificationFailed, reason
    end

    def deep_freeze(value)
      case value
      when Hash
        value.each { |key, item| key.freeze; deep_freeze(item) }
      when Array
        value.each { |item| deep_freeze(item) }
      end
      value.freeze
    end
  end
end
