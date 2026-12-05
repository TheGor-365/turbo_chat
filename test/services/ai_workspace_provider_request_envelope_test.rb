require "test_helper"

class AiWorkspaceProviderRequestEnvelopeTest < ActiveSupport::TestCase
  def body(content: "Проверка заказа: quantity не согласовано.", **overrides)
    JSON.generate({
      model: AiWorkspace::Providers::XaiResponses::MODEL,
      input: [{role: "system", content: "Preserve facts."}, {role: "user", content: content}],
      store: false, tools: [], max_output_tokens: 384
    }.merge(overrides))
  end

  def inspect_body(raw)
    AiWorkspace::ProviderRequestEnvelope.inspect!(body: raw,
      expected_model: AiWorkspace::Providers::XaiResponses::MODEL)
  end

  test "exact request measurements are deterministic without claiming a token count or price" do
    raw = body
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      envelope = inspect_body(raw)
      assert_equal raw.bytesize, envelope.fetch(:request_bytes)
      content_bytes = JSON.parse(raw).fetch("input").sum { |row| row.fetch("content").bytesize }
      assert_equal content_bytes, envelope.fetch(:input_content_bytes)
      assert_equal content_bytes + 256, envelope.fetch(:input_token_proxy)
      assert_equal 384, envelope.fetch(:max_output_tokens)
      assert_equal false, envelope.fetch(:pricing_verified)
      assert_equal false, envelope.fetch(:expanded_context_authorized)
      assert_nil envelope.fetch(:estimated_cost_usd)
      assert envelope.frozen?
      assert_equal envelope, inspect_body(raw)
    end
  end

  test "oversized wrong model unsafe roles output cap storage and tools fail locally" do
    invalid = [body(content: "x" * 65_536), body(model: "unapproved"),
      body(store: true), body(tools: [{"type" => "web_search"}]),
      body(max_output_tokens: 801), body(max_output_tokens: "384"),
      body(input: [{role: "user", content: "Not trusted."}, {role: "system", content: "Wrong order."}]),
      "{broken"]
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      invalid.each do |raw|
        assert_raises(AiWorkspace::Errors::InvalidSelection) { inspect_body(raw) }
      end
    end
  end

  test "hypothetical capacity respects both monetary and model window ceilings with output and fee reserved" do
    # Synthetic arithmetic only, not current xAI prices.
    args = {context_window_tokens: 100_000, output_tokens: 800,
      input_ticks_per_million: 20_000_000_000, output_ticks_per_million: 50_000_000_000,
      fixed_fee_ticks: 100_000_000, framing_tokens: 256}
    calculator = AiWorkspace::ProviderRequestEnvelope
    assert_equal 42_744, calculator.input_token_capacity!(**args)
    assert_equal 8_944, calculator.input_token_capacity!(**args.merge(context_window_tokens: 10_000))
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      calculator.input_token_capacity!(**args.merge(fixed_fee_ticks: 1_000_000_000))
    end
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      calculator.input_token_capacity!(**args.merge(input_ticks_per_million: 0))
    end
  end
end
