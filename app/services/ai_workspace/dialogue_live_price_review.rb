# frozen_string_literal: true

module AiWorkspace
  # Local comparison only. The text tokenizer omits inference framing:
  # https://docs.grok.com/developers/faq/billing
  # No prompt leaves this process. The catalog is not an account quote.
  class DialogueLivePriceReview
    RATES = {
      "prompt_text_token_price" => :short_input_ticks_per_million,
      "completion_text_token_price" => :short_output_ticks_per_million,
      "prompt_text_token_price_long_context" => :long_input_ticks_per_million,
      "completion_text_token_price_long_context" => :long_output_ticks_per_million
    }.freeze

    def observe(prepared:)
      return report(:invalid_wire) unless prepared.instance_of?(DialogueLiveRequestBinding::Prepared)
      binding = DialoguePaidRequestBinding.build!(body: prepared.body, **prepared.scope)
      return report(:invalid_wire) unless binding == prepared.binding &&
        binding[:request_hmac] == prepared.metadata.fetch(:request_hmac)

      store = DialogueProviderProfileStore.new
      current = store.observe_current
      return report(:catalog_unavailable) unless current[:status] == :verified &&
        current[:provider_identity_verified] && current[:model_access_verified] &&
        current[:profile_fingerprint] == prepared.scope.fetch(:provider_profile_fingerprint)
      profile = AiDialogueProviderProfile.find_by(id: current.fetch(:profile_id),
        verification_origin: "live_api", profile_fingerprint: current[:profile_fingerprint])
      return report(:catalog_unavailable) unless profile&.integrity_valid? && profile.expires_at > Time.current
      return report(:catalog_model_mismatch) unless profile.model_catalog_id == binding.fetch(:model) &&
        profile.model == binding.fetch(:model)
      tariff = PublishedXaiTariff.for_model(binding.fetch(:model))
      return report(:catalog_rate_mismatch) unless tariff && matches?(profile.model_pricing, tariff)

      envelope = ProviderRequestEnvelope.inspect!(body: prepared.body, expected_model: binding.fetch(:model))
      output = binding.fetch(:max_output_tokens)
      fee = DialoguePaidRequestBinding::PUBLISHED_REJECTION_FEE_TICKS
      # Total input INCLUDING framing. Reserve the full output allowance and
      # add the rejection fee defensively, without assuming both are billed.
      capacity = ProviderRequestEnvelope.input_token_capacity!(
        context_window_tokens: tariff.fetch(:context_window_tokens), output_tokens: output,
        input_ticks_per_million: tariff.fetch(:short_input_ticks_per_million),
        output_ticks_per_million: tariff.fetch(:short_output_ticks_per_million),
        fixed_fee_ticks: fee, framing_tokens: 0)
      capacity = [capacity, tariff.fetch(:long_context_threshold) - 1].min
      proxy = envelope.fetch(:input_token_proxy)
      cost = PublishedXaiTariff.scenario!(input_tokens: proxy, output_tokens: output) + fee
      return report(:catalog_unavailable) unless store.observe_current == current && profile.expires_at > Time.current

      report(proxy > capacity ? :proxy_exceeds_capacity : :catalog_matches,
        total_input_capacity_scenario: capacity, input_token_proxy: proxy,
        output_token_allowance: output, rejection_allowance_ticks: fee,
        cost_ticks_scenario: cost, headroom_ticks_scenario: binding.fetch(:reserved_ticks) - cost)
    rescue Errors::InvalidSelection, KeyError, ArgumentError, TypeError
      report(:invalid_wire)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      report(:catalog_unavailable)
    end

    private

    def matches?(prices, tariff)
      # 10^10 ticks/USD / 100 cents/USD / 10^8 tokens = 1 tick/token
      # for each catalog cent per 100M tokens. No cache discount assumed.
      prices.is_a?(Hash) && prices["unit"] == "usd_cents_per_100m_tokens" &&
        prices["long_context_threshold"].eql?(tariff.fetch(:long_context_threshold)) &&
        RATES.all? do |field, key|
          value = prices[field]
          value.instance_of?(Integer) && value.positive? && value * 1_000_000 == tariff.fetch(key)
        end
    end

    def report(status, **fields)
      {status: status, tokenization_verified: false, pricing_verified: false,
        exact_quote_verified: false, paid_authorized: false, send_authorized: false}.merge(fields).freeze
    end
  end
end
