# frozen_string_literal: true

require "json"
require "digest"

module AiWorkspace
  # C1/T5: one local guard for the exact serialized provider request.
  # Bytes are measured, not tokenized. The byte proxy is deliberately
  # pessimistic for ordinary text but is NOT a verified tokenizer bound.
  # The current envelope does not authorize larger context or new prices.
  class ProviderRequestEnvelope
    VERSION = 2
    MAX_REQUEST_BYTES = 65_536
    MAX_OUTPUT_TOKENS = 800
    FRAME_TOKEN_ALLOWANCE = 256
    MILLION = 1_000_000

    def self.inspect!(body:, expected_model:)
      unless body.instance_of?(String) && body.valid_encoding? &&
          body.bytesize.between?(1, MAX_REQUEST_BYTES)
        deny!
      end
      payload = JSON.parse(body)
      unless payload.is_a?(Hash) && payload["model"] == expected_model &&
          payload["store"] == false && payload["tools"] == [] &&
          payload["max_output_tokens"].instance_of?(Integer) &&
          payload["max_output_tokens"].between?(1, MAX_OUTPUT_TOKENS) &&
          payload["input"].is_a?(Array) && payload["input"].size == 2
        deny!
      end
      inputs = payload.fetch("input")
      unless inputs.map { |item| item.is_a?(Hash) ? item["role"] : nil } == %w[system user] &&
          inputs.all? { |item| item["content"].instance_of?(String) && item["content"].present? }
        deny!
      end
      content_bytes = inputs.sum { |item| item.fetch("content").bytesize }
      proxy = content_bytes + FRAME_TOKEN_ALLOWANCE
      # Published rates are dated evidence, not a live account quote or a
      # verified tokenizer bound. Never treat this scenario as a spend cap.
      tariff = PublishedXaiTariff.for_model(payload.fetch("model"))
      scenario = if tariff && payload.dig("reasoning", "effort") == "none"
        PublishedXaiTariff.scenario!(input_tokens: proxy,
          output_tokens: payload.fetch("max_output_tokens"))
      end
      {
        policy_version: VERSION, request_bytes: body.bytesize,
        input_content_bytes: content_bytes,
        input_token_proxy: proxy,
        token_count_method: "utf8_bytes_plus_framing_proxy_not_tokenizer",
        max_request_bytes: MAX_REQUEST_BYTES,
        max_output_tokens: payload.fetch("max_output_tokens"),
        reserved_ticks: PostgresUsageLedger::REQUEST_TICKS,
        pricing_verified: false, estimated_cost_usd: nil,
        published_tariff: tariff, illustrative_cost_ticks: scenario,
        expanded_context_authorized: false
      }.freeze
    rescue JSON::ParserError, EncodingError, ArgumentError, TypeError
      deny!
    end

    # Pure capacity calculation for a FUTURE verified tariff and tokenizer.
    # The calculation is generic; published rates alone do not verify actual billing.
    # All prices use integer ledger ticks per million tokens; include the
    # entire output allocation, fixed fees and model framing reserve.
    # Callers must establish authoritative rate/window/tokenizer evidence
    # before adopting this capacity in runtime. This is not a spend permit.
    def self.input_token_capacity!(context_window_tokens:, output_tokens:,
      input_ticks_per_million:, output_ticks_per_million:, fixed_fee_ticks:,
      framing_tokens: FRAME_TOKEN_ALLOWANCE)
      values = [context_window_tokens, output_tokens, input_ticks_per_million,
        output_ticks_per_million, fixed_fee_ticks, framing_tokens]
      deny! unless values.all? { |v| v.instance_of?(Integer) && v >= 0 } &&
        input_ticks_per_million.positive? && output_ticks_per_million.positive? &&
        output_tokens.between?(1, MAX_OUTPUT_TOKENS)
      output_cost = (output_tokens * output_ticks_per_million + MILLION - 1) / MILLION
      available_ticks = PostgresUsageLedger::REQUEST_TICKS - fixed_fee_ticks - output_cost
      window_capacity = context_window_tokens - output_tokens - framing_tokens
      monetary_capacity = available_ticks * MILLION / input_ticks_per_million - framing_tokens
      capacity = [window_capacity, monetary_capacity].min
      deny! unless capacity.positive?
      capacity
    end

    # C1/T5 offline whole-payload capacity scenario. Counts must be supplied
    # explicitly for this exact serialized request, not inferred from a
    # character ceiling or a previous prompt. A digest is an identity check,
    # NOT proof that the supplied counts came from a trusted tokenizer.
    # No runtime caller, network, tokenization, reservation or spend authority.
    def self.capacity_scenario!(body:, expected_model:, body_sha256:,
      content_tokens:, framing_tokens:)
      envelope = inspect!(body: body, expected_model: expected_model)
      payload = JSON.parse(body)
      tariff = PublishedXaiTariff.for_model(expected_model)
      deny! unless tariff && payload.dig("reasoning", "effort") == "none" &&
        body_sha256.is_a?(String) && body_sha256 == Digest::SHA256.hexdigest(body) &&
        content_tokens.instance_of?(Integer) && content_tokens.positive? &&
        framing_tokens.instance_of?(Integer) && framing_tokens >= 0
      output = envelope.fetch(:max_output_tokens)
      input = content_tokens + framing_tokens
      window = tariff.fetch(:context_window_tokens)
      window_remaining = window - input - output
      # Use the complete supplied input count (including framing) for tariff
      # band selection, and reserve the entire permitted output allocation.
      scenario_ticks = PublishedXaiTariff.scenario!(input_tokens: input,
        output_tokens: output) if window_remaining >= 0
      reserve = envelope.fetch(:reserved_ticks)
      # For this dated profile the current reservation is exhausted before
      # the long-context band. Never extrapolate short pricing into it.
      short_limit = input_token_capacity!(
        context_window_tokens: window, output_tokens: output,
        input_ticks_per_million: tariff.fetch(:short_input_ticks_per_million),
        output_ticks_per_million: tariff.fetch(:short_output_ticks_per_million),
        fixed_fee_ticks: 0, framing_tokens: 0)
      short_limit = [short_limit, tariff.fetch(:long_context_threshold) - 1].min
      {
        wire_bytes: envelope.fetch(:request_bytes),
        wire_headroom_bytes: MAX_REQUEST_BYTES - envelope.fetch(:request_bytes),
        supplied_content_tokens: content_tokens, supplied_framing_tokens: framing_tokens,
        supplied_total_input_tokens: input, output_tokens_reserved: output,
        model_window_headroom_tokens_scenario: window_remaining,
        short_band_input_headroom_tokens_scenario: short_limit - input,
        illustrative_cost_ticks: scenario_ticks,
        reservation_headroom_ticks_scenario: (reserve - scenario_ticks if scenario_ticks),
        fits_model_window_scenario: window_remaining >= 0,
        fits_reservation_scenario: !scenario_ticks.nil? && scenario_ticks <= reserve,
        tokenization_verified: false, pricing_verified: false,
        expanded_context_authorized: false
      }.freeze
    end

    def self.deny!
      raise Errors::InvalidSelection, "Invalid or oversized provider request envelope."
    end
    private_class_method :deny!
  end
end
