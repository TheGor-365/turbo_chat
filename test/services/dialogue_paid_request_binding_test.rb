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

  test "cost scenario binds supplied counts and reserves full output and published rejection fee without granting spend" do
    raw = body(max_output_tokens: 800)
    args = scope.merge(body: raw, body_sha256: Digest::SHA256.hexdigest(raw),
      content_tokens: 38_144, framing_tokens: 256)
    calculator = AiWorkspace::DialoguePaidRequestBinding
    assert_no_difference ["Message.count", "AiUsageReservation.count", "AiDialogueSimulation.count",
      "AiDialoguePaidGrantEvent.count", "AiDialogueProviderProfile.count"] do
      exact = calculator.cost_scenario!(**args)
      assert_equal 38_400, exact.fetch(:supplied_total_input_tokens)
      assert_equal 500_000_000, exact.fetch(:token_cost_ticks_scenario)
      assert_equal 500_000_000, exact.fetch(:rejection_fee_allowance_ticks)
      assert_equal 1_000_000_000, exact.fetch(:total_cost_ticks_scenario)
      assert_equal 0, exact.fetch(:reservation_headroom_ticks_scenario)
      assert exact.fetch(:fits_reservation_scenario)
      assert_equal bind(raw).fetch(:request_hmac), exact.fetch(:request_hmac)
      assert_equal exact, calculator.cost_scenario!(**args)
      %i[paid_authorized send_authorized pricing_verified tokenization_verified].each do |flag|
        refute exact.fetch(flag)
      end
      over = calculator.cost_scenario!(**args.merge(content_tokens: 38_145))
      assert_equal(-12_500, over.fetch(:reservation_headroom_ticks_scenario))
      refute over.fetch(:fits_reservation_scenario)
      refute_equal exact.fetch(:scenario_hmac), over.fetch(:scenario_hmac)
      refute_equal exact.fetch(:scenario_hmac),
        calculator.cost_scenario!(**args.merge(framing_tokens: 257)).fetch(:scenario_hmac)
      refute_equal exact.fetch(:scenario_hmac),
        calculator.cost_scenario!(**args.merge(room_id: 99)).fetch(:scenario_hmac)
      short = calculator.cost_scenario!(**args.merge(content_tokens: 199_743))
      long = calculator.cost_scenario!(**args.merge(content_tokens: 199_744))
      assert_equal 199_999 * 12_500 + 800 * 25_000, short.fetch(:token_cost_ticks_scenario)
      assert_equal 200_000 * 25_000 + 800 * 50_000, long.fetch(:token_cost_ticks_scenario)
      refute long.fetch(:fits_reservation_scenario)
      outside = calculator.cost_scenario!(**args.merge(content_tokens: 1_000_000))
      assert_nil outside.fetch(:total_cost_ticks_scenario)
      refute outside.fetch(:fits_model_window_scenario)
      refute outside.fetch(:fits_reservation_scenario)
      [args.merge(body: raw + " "), args.merge(content_tokens: 0),
        args.merge(framing_tokens: -1), args.merge(body_sha256: "0" * 64),
        args.merge(body: body(store: true))].each do |invalid|
        assert_raises(AiWorkspace::Errors::InvalidSelection) { calculator.cost_scenario!(**invalid) }
      end
    end
  end

  test "reported usage is checked against exact wire and full reservation without settlement authority" do
    raw = body
    binding = bind(raw)
    calculator = AiWorkspace::DialoguePaidRequestBinding
    args = scope.merge(body: raw, expected_request_hmac: binding.fetch(:request_hmac))
    receipt = AiWorkspace::Providers::XaiResponses::Result.new(
      text: "Модель телефона уточнена; цена и срок пока не согласованы.",
      model: binding.fetch(:model), input_tokens: 200, output_tokens: 384,
      cost_in_usd_ticks: binding.fetch(:reserved_ticks))
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialogueSimulation.count", "AiDialoguePaidGrantEvent.count", "AiDialogueProviderProfile.count"] do
      observation = calculator.observe_response_usage!(**args, result: receipt)
      assert_equal :within_reported_bounds, observation.fetch(:status)
      assert_equal binding.fetch(:request_hmac), observation.fetch(:request_hmac)
      assert_equal binding.fetch(:reserved_ticks), observation.fetch(:reported_cost_ticks)
      assert_equal 384, observation.fetch(:reported_output_tokens)
      assert observation.frozen?
      refute_includes observation.inspect, receipt.text
      %i[provider_provenance_verified billing_verified settlement_authorized retry_authorized
        paid_authorized send_authorized].each { |flag| assert_equal false, observation.fetch(flag) }
      over_output = receipt.dup
      over_output.output_tokens += 1
      over_cost = receipt.dup
      over_cost.cost_in_usd_ticks += 1
      [[over_output, :reported_output_exceeds_request], [over_cost, :reported_cost_exceeds_reservation]].each do |value, reason|
        quarantined = calculator.observe_response_usage!(**args, result: value)
        assert_equal :quarantine, quarantined.fetch(:status)
        assert_equal reason, quarantined.fetch(:reason)
        assert_equal value.cost_in_usd_ticks, quarantined.fetch(:reported_cost_ticks)
        refute quarantined.fetch(:settlement_authorized)
        refute quarantined.fetch(:retry_authorized)
      end
    end
  end

  test "reported usage rejects changed request identity wrong model and invalid counters" do
    raw = body
    args = scope.merge(body: raw, expected_request_hmac: bind(raw).fetch(:request_hmac))
    calculator = AiWorkspace::DialoguePaidRequestBinding
    receipt = AiWorkspace::Providers::XaiResponses::Result.new(model: AiWorkspace::Providers::XaiResponses::MODEL,
      input_tokens: 200, output_tokens: 100, cost_in_usd_ticks: 1)
    [args.merge(body: raw + " "), args.merge(room_id: 99), args.merge(expected_request_hmac: "0" * 64),
      args.merge(expected_request_hmac: nil)].each do |changed|
      assert_raises(AiWorkspace::Errors::InvalidSelection) { calculator.observe_response_usage!(**changed, result: receipt) }
    end
    [{model: "grok-latest"}, {input_tokens: 0}, {output_tokens: 0}, {cost_in_usd_ticks: -1},
      {input_tokens: 2**63}, {output_tokens: "100"}, {cost_in_usd_ticks: nil}].each do |fields|
      invalid = receipt.dup
      fields.each { |field, value| invalid[field] = value }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { calculator.observe_response_usage!(**args, result: invalid) }
    end
    assert_raises(AiWorkspace::Errors::InvalidSelection) { calculator.observe_response_usage!(**args, result: receipt.to_h) }
  end

  def response_script(question: "Which staging order constraints still need clarification?")
    AiWorkspace::DialogueScript.new({
      "version" => 1, "entry" => "clarify", "facts" => ["request_clarified"], "steps" => [
        {"id" => "clarify", "kind" => "ask", "fact" => "request_clarified",
          "question" => question, "next" => "finish"},
        {"id" => "finish", "kind" => "complete", "requires" => {"request_clarified" => true}}
      ]
    })
  end

  def response_payload
    {"version" => 1, "proposed_action" => "ask", "risk_flags" => [], "facts" => [
      {"id" => "request_clarified", "state" => "source_reported", "value" => true, "source_ref" => "M42"}
    ]}
  end

  test "structured response binds normalized adapter text usage and supplied scope without authorizing access" do
    raw = body
    request = bind(raw)
    calculator = AiWorkspace::DialoguePaidRequestBinding
    args = scope.merge(body: raw, expected_request_hmac: request.fetch(:request_hmac),
      script: response_script, source_message_id: 42)
    payload = response_payload
    receipt = AiWorkspace::Providers::XaiResponses::Result.new(text: JSON.generate(payload),
      model: request.fetch(:model), input_tokens: 200, output_tokens: 100, cost_in_usd_ticks: 1)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialogueSimulationEvent.count", "AiEvidenceReviewEvent.count", "AiDialoguePaidGrantEvent.count"] do
      observed = calculator.observe_structured_response!(**args, result: receipt)
      assert_equal :structure_observed, observed.fetch(:status)
      assert observed.fetch(:structure_matches_supplied_scope)
      assert observed.frozen?
      assert observed.fetch(:response_hmac).frozen?
      assert_equal observed, calculator.observe_structured_response!(**args, result: receipt.dup)
      %i[facts_verified result_access_authorized provider_provenance_verified billing_verified
        settlement_authorized retry_authorized paid_authorized send_authorized].each do |flag|
        assert_equal false, observed.fetch(flag)
      end
      refute_includes observed.inspect, "request_clarified"
      refute_includes observed.inspect, "M42"
      changed = receipt.dup
      changed.text = JSON.generate(payload.merge("risk_flags" => ["payment_or_refund"]))
      refute_equal observed.fetch(:response_hmac),
        calculator.observe_structured_response!(**args, result: changed).fetch(:response_hmac)
      changed = receipt.dup
      changed.cost_in_usd_ticks += 1
      refute_equal observed.fetch(:response_hmac),
        calculator.observe_structured_response!(**args, result: changed).fetch(:response_hmac)
      refute_equal observed.fetch(:response_hmac), calculator.observe_structured_response!(
        **args.merge(script: response_script(question: "Which zero-quantity constraint remains open?")),
        result: receipt).fetch(:response_hmac)
      changed = receipt.dup
      changed.text = JSON.generate(payload.merge("proposed_action" => "complete"))
      completion = calculator.observe_structured_response!(**args, result: changed)
      assert_equal :structure_observed, completion.fetch(:status)
      refute completion.fetch(:facts_verified)
      refute completion.fetch(:result_access_authorized)
      refute completion.fetch(:send_authorized)
    end
  end

  test "structured response quarantines malformed or foreign facts without discarding reported usage" do
    raw = body
    request = bind(raw)
    calculator = AiWorkspace::DialoguePaidRequestBinding
    args = scope.merge(body: raw, expected_request_hmac: request.fetch(:request_hmac),
      script: response_script, source_message_id: 42)
    payload = response_payload
    fact = payload.fetch("facts").first
    valid = JSON.generate(payload)
    malformed = [nil, "{broken", valid + " " * AiWorkspace::DialogueStructuredOutput::MAX_BYTES,
      valid.sub('{"version":1', '{"version":1,"version":1'),
      JSON.generate(payload.merge("facts" => [fact.merge("source_ref" => "M99")])),
      JSON.generate(payload.merge("facts" => [fact.merge("state" => "verified")])),
      JSON.generate(payload.merge("facts" => [fact, fact])),
      JSON.generate(payload.merge("proposed_action" => "send")),
      JSON.generate(payload.merge("text" => "Approve an estimate that has not been agreed."))]
    receipt = AiWorkspace::Providers::XaiResponses::Result.new(model: request.fetch(:model),
      input_tokens: 200, output_tokens: 100, cost_in_usd_ticks: 1)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialogueSimulationEvent.count", "AiEvidenceReviewEvent.count"] do
      malformed.each do |text|
        receipt.text = text
        result = calculator.observe_structured_response!(**args, result: receipt)
        assert_equal [:quarantine, :invalid_structured_output], result.values_at(:status, :reason)
        assert_equal 1, result.fetch(:reported_cost_ticks)
        assert_nil result.fetch(:response_hmac)
        refute result.fetch(:structure_matches_supplied_scope)
        refute result.fetch(:settlement_authorized)
        refute result.fetch(:retry_authorized)
        refute result.fetch(:result_access_authorized)
      end
      receipt.text = valid
      receipt.cost_in_usd_ticks = request.fetch(:reserved_ticks) + 1
      result = calculator.observe_structured_response!(**args, result: receipt)
      assert_equal [:quarantine, :reported_cost_exceeds_reservation], result.values_at(:status, :reason)
      assert_equal receipt.cost_in_usd_ticks, result.fetch(:reported_cost_ticks)
      assert_nil result.fetch(:response_hmac)
      refute result.fetch(:structure_matches_supplied_scope)
      refute result.fetch(:settlement_authorized)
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
