# frozen_string_literal: true

module AiWorkspace
  # Dated public GLOBAL endpoint list prices, checked 2026-12-05.
  # Source: https://docs.x.ai/developers/pricing
  # Model: https://docs.x.ai/developers/models/grok-4.3
  # 1 USD = 10^10 ledger ticks. No cache discount or account-specific
  # pricing assumed. This profile is not a live quote or spend authority.
  class PublishedXaiTariff
    PROFILE = {
      model: "grok-4.3", checked_on: "2026-12-05", endpoint_scope: "global",
      context_window_tokens: 1_000_000, long_context_threshold: 200_000,
      short_input_ticks_per_million: 12_500_000_000,
      short_output_ticks_per_million: 25_000_000_000,
      long_input_ticks_per_million: 25_000_000_000,
      long_output_ticks_per_million: 50_000_000_000
    }.freeze

    def self.for_model(model)
      PROFILE if model == PROFILE.fetch(:model)
    end

    # Explicit scenario using supplied counts, not a tokenizer or a quote.
    # Only runtime none-effort text requests receive a proxy-based scenario;
    # hidden reasoning is not bounded by the visible output token cap.
    def self.scenario!(input_tokens:, output_tokens:)
      unless input_tokens.instance_of?(Integer) && input_tokens >= 0 &&
          output_tokens.instance_of?(Integer) && output_tokens >= 0 &&
          input_tokens + output_tokens <= PROFILE.fetch(:context_window_tokens)
        raise Errors::InvalidSelection, "Invalid pricing scenario."
      end
      tier = input_tokens >= PROFILE.fetch(:long_context_threshold) ? :long : :short
      input = PROFILE.fetch(:"#{tier}_input_ticks_per_million")
      output = PROFILE.fetch(:"#{tier}_output_ticks_per_million")
      (input_tokens * input + output_tokens * output + 999_999) / 1_000_000
    end

    # Hypothetical short-rate capacity before real tokenizer/overhead proof.
    # Limit to below long-context threshold, including framing tokens.
    def self.short_band_capacity!(output_tokens:)
      framing = ProviderRequestEnvelope::FRAME_TOKEN_ALLOWANCE
      capacity = ProviderRequestEnvelope.input_token_capacity!(
        context_window_tokens: PROFILE.fetch(:context_window_tokens),
        output_tokens: output_tokens, framing_tokens: framing,
        input_ticks_per_million: PROFILE.fetch(:short_input_ticks_per_million),
        output_ticks_per_million: PROFILE.fetch(:short_output_ticks_per_million),
        fixed_fee_ticks: 0)
      [capacity, PROFILE.fetch(:long_context_threshold) - 1 - framing].min
    end
  end
end
