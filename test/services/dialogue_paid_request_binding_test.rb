require "test_helper"

class DialoguePaidRequestBindingTest < ActiveSupport::TestCase
  def body(**overrides)
    JSON.generate({
      model: AiWorkspace::Providers::XaiResponses::MODEL,
      input: [{role: "system", content: "Ask for a missing fact; do not make commitments."},
        {role: "user", content: "Для ремонта телефона модель уточнена, стоимость и сроки ещё не согласованы."}],
      store: false, tools: [], max_output_tokens: 384, reasoning: {effort: "none"}
    }.merge(overrides))
  end

  def scope
    {actor_id: 1, room_id: 2, policy_id: 3, policy_revision: 4, activation_event_id: 5,
      run_id: 6, sequence: 7, attempt_fingerprint: "a" * 64, evidence_fingerprint: "b" * 64,
      owner_grant_fingerprint: "c" * 64, provider_profile_fingerprint: "d" * 64}
  end

  def bind(raw = body, **overrides)
    AiWorkspace::DialoguePaidRequestBinding.build!(body: raw, **scope.merge(overrides))
  end

  test "exact wire and every scope field are bound but no grant or spend authority is issued" do
    assert_no_difference ["Message.count", "AiUsageReservation.count", "AiDialogueSimulation.count"] do
      raw = body
      baseline = bind(raw)
      assert_equal baseline, bind(raw.dup)
      assert_equal raw.bytesize, baseline.fetch(:request_bytes)
      assert_equal AiWorkspace::PostgresUsageLedger::REQUEST_TICKS, baseline.fetch(:reserved_ticks)
      assert_equal "reply_unattended", baseline.fetch(:purpose)
      assert_equal 384, baseline.fetch(:max_output_tokens)
      assert baseline.frozen?
      assert baseline.fetch(:request_hmac).frozen?
      %i[paid_authorized send_authorized pricing_verified tokenization_verified].each do |key|
        assert_equal false, baseline.fetch(key)
      end
      refute_includes baseline.inspect, "Для ремонта"
      scope.each do |field, value|
        changed = value.is_a?(Integer) ? value + 10 : "e" * 64
        refute_equal baseline.fetch(:request_hmac), bind(raw, **{field => changed}).fetch(:request_hmac), field.to_s
      end
      refute_equal baseline.fetch(:request_hmac), bind(raw + " ").fetch(:request_hmac)
      refute_equal baseline.fetch(:request_hmac), bind(body(max_output_tokens: 385)).fetch(:request_hmac)
    end
  end

  test "rejects unsupported transport fields duplicate keys unsafe controls and invalid identities" do
    raw = body
    invalid = [body(model: "grok-latest"), body(store: true), body(tools: [{"type" => "web_search"}]),
      body(reasoning: {effort: "low"}), body(reasoning: {effort: "none", extra: true}),
      body(max_output_tokens: 801), body(max_output_tokens: "384"),
      body(input: [{role: "system", content: "Approved instruction", name: "override"},
        {role: "user", content: "Repair requested; model not yet confirmed."}]),
      body(previous_response_id: "external"), body(stream: true), body(temperature: 0),
      raw.sub('"store":false', '"store":true,"store":false'),
      raw.sub('"effort":"none"', '"effort":"low","effort":"none"'),
      raw.sub('"role":"system"', '"role":"user","role":"system"'),
      raw + " " * AiWorkspace::ProviderRequestEnvelope::MAX_REQUEST_BYTES, "{broken"]
    assert_no_difference ["Message.count", "AiUsageReservation.count", "AiDialogueSimulation.count"] do
      invalid.each do |candidate|
        assert_raises(AiWorkspace::Errors::InvalidSelection) { bind(candidate) }
      end
      [ {actor_id: 0}, {room_id: "2"}, {sequence: -1}, {run_id: 2**63},
        {owner_grant_fingerprint: nil}, {provider_profile_fingerprint: "x" * 64},
        {evidence_fingerprint: "a" * 63} ].each do |overrides|
        assert_raises(AiWorkspace::Errors::InvalidSelection) { bind(raw, **overrides) }
      end
    end
  end
end
