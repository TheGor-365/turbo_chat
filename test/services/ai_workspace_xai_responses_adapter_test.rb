require "test_helper"
require "minitest/mock"

class XaiResponsesAdapterTest < ActiveSupport::TestCase
  FakeResponse = Struct.new(:code, :body)
  def setup
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    @prepared = AiWorkspace::OwnDraftPreflight.new.prepare(
      actor: alice, room: room, preset_id: "polish_clarity",
      approved_preview: true, draft_text: "Please check my draft.")
  end

  def provider_response(text: "Please review my draft.", status: "completed")
    {
      status: status, model: "grok-4.3",
      output: [{ type: "message", role: "assistant",
        content: [{ type: "output_text", text: text }] }],
      usage: { input_tokens: 60, output_tokens: 35, cost_in_usd_ticks: 162500 }
    }.to_json
  end

  test "fixed xAI Responses shape sends only own draft without storage or tools" do
    transmitted = nil
    adapter = AiWorkspace::Providers::XaiResponses.new(
      api_key: "xai-test-key-never-real",
      transport: ->(request) {
        transmitted = request
        FakeResponse.new("200", provider_response)
      })
    output = adapter.generate!(@prepared)

    assert_equal "/v1/responses", transmitted.path
    assert_equal "Bearer xai-test-key-never-real", transmitted["Authorization"]
    payload = JSON.parse(transmitted.body)
    assert_equal "grok-4.3", payload["model"]
    assert_equal false, payload["store"]
    assert_equal [], payload["tools"]
    assert_equal 800, payload["max_output_tokens"]
    assert_equal({ "effort" => "low" }, payload["reasoning"])
    assert_equal "system", payload["input"][0]["role"]
    assert_equal "user", payload["input"][1]["role"]
    assert_equal "Please check my draft.", payload["input"][1]["content"]
    assert_includes payload["input"][0]["content"], "Correct spelling, grammar"
    assert_includes payload["input"][0]["content"], "do not return an unchanged copy"
    assert_includes payload["input"][0]["content"], "If the draft is already correct"
    assert_not_includes transmitted.body, "xai-test-key-never-real"
    compiled = AiWorkspace::Providers::XaiResponses.compile_own_draft(@prepared)
    assert_equal compiled.fetch(:body), transmitted.body
    envelope = compiled.fetch(:request_envelope)
    assert_equal transmitted.body.bytesize, envelope.fetch(:request_bytes)
    assert_equal 800, envelope.fetch(:max_output_tokens)
    assert_equal AiWorkspace::PostgresUsageLedger::REQUEST_TICKS, envelope.fetch(:reserved_ticks)
    assert_equal false, envelope.fetch(:pricing_verified)
    assert_nil envelope.fetch(:estimated_cost_usd)
    assert_equal compiled.fetch(:request_metadata), output.request_metadata
    assert_equal payload.fetch("input").first.fetch("content"), output.request_metadata.fetch(:system_instruction)
    assert compiled.frozen?
    assert compiled.fetch(:body).frozen?
    assert output.request_metadata.fetch(:system_instruction).frozen?
    assert_equal payload.fetch("input").first.fetch("content"),
      output.request_metadata.fetch(:prompt_sections).map { |part| part.fetch(:text) }.join(" ")
    assert_equal "Please review my draft.", output.text
    assert_equal 162500, output.cost_in_usd_ticks
    assert_equal "low", output.request_metadata.fetch(:reasoning_effort)
    assert_equal 800, output.request_metadata.fetch(:max_output_tokens)
    assert_equal false, output.request_metadata.fetch(:provider_storage)
    assert_equal false, output.request_metadata.fetch(:room_instructions_included)
    assert_includes output.request_metadata.fetch(:editorial_instruction), "Correct spelling, grammar"
    assert_nil output.request_metadata.fetch(:context_instruction)
    assert_not_includes output.request_metadata.to_json, "Please check my draft."
    assert_not_includes output.request_metadata.to_json, "xai-test-key-never-real"
    assert_not AiWorkspace::Gateway.configured?
  end


  test "legacy Reply and every Task compile the exact body dispatched without storage or tools" do
    text = "Please review the checkout validation. The deadline and quote are not confirmed."
    row = AiWorkspace::ReplyContextBuilder::Row.new(
      message_id: 123, speaker: "participant_1", text: text, truncated: false).freeze
    bundle = AiWorkspace::ReplyContextBuilder::Bundle.new(
      version: AiWorkspace::ReplyContextBuilder::VERSION, rows: [row].freeze,
      source_ids: [123].freeze, characters: text.length).freeze
    hint = "Keep the scope precise and flag missing commitments."
    bodies = []
    adapter = AiWorkspace::Providers::XaiResponses.new(
      api_key: "xai-test-key-never-real", transport: ->(request) {
        bodies << request.body
        FakeResponse.new("200", provider_response)
      })
    compiler = AiWorkspace::Providers::XaiResponses

    reply = compiler.compile_reply(bundle, hint: hint)
    assert_empty bodies
    adapter.generate_reply!(bundle, hint: hint)
    assert_equal reply.fetch(:body), bodies.last
    assert_equal bodies.last.bytesize, reply.fetch(:request_envelope).fetch(:request_bytes)
    assert_equal 384, reply.fetch(:request_envelope).fetch(:max_output_tokens)
    assert_equal({
      "model" => "grok-4.3",
      "input" => [
        { "role" => "system", "content" => AiWorkspace::ContextReplyPromptV1::SYSTEM },
        { "role" => "user", "content" => AiWorkspace::ContextReplyPromptV1.user_input(bundle: bundle, hint: hint) }
      ],
      "store" => false, "tools" => [], "max_output_tokens" => 384,
      "reasoning" => { "effort" => "none" }
    }, JSON.parse(bodies.last))
    assert reply.frozen?
    assert reply.fetch(:body).frozen?

    AiWorkspace::ConversationTaskV1::TASKS.each do |kind, spec|
      before = bodies.length
      compiled = compiler.compile_context_task(bundle, kind: kind, hint: hint)
      assert_equal before, bodies.length
      adapter.generate_context_task!(bundle, kind: kind, hint: hint)
      assert_equal before + 1, bodies.length
      assert_equal compiled.fetch(:body), bodies.last
      assert_equal bodies.last.bytesize, compiled.fetch(:request_envelope).fetch(:request_bytes)
      assert_equal JSON.parse(bodies.last).fetch("max_output_tokens"),
        compiled.fetch(:request_envelope).fetch(:max_output_tokens)
      assert_equal({
        "model" => "grok-4.3",
        "input" => [
          { "role" => "system", "content" => spec.fetch(:system) },
          { "role" => "user", "content" => AiWorkspace::ConversationTaskV1.user_input(bundle: bundle, kind: kind, hint: hint) }
        ],
        "store" => false, "tools" => [], "max_output_tokens" => spec.fetch(:max_output_tokens),
        "reasoning" => { "effort" => "none" }
      }, JSON.parse(bodies.last))
      assert compiled.frozen?
      assert compiled.fetch(:body).frozen?
    end
    assert_equal 1 + AiWorkspace::ConversationTaskV1::TASKS.size, bodies.uniq.size
  end

  test "legacy compiler rejects invalid context and unsupported task before transport" do
    adapter = AiWorkspace::Providers::XaiResponses.new(
      api_key: "xai-test-key-never-real", transport: ->(_request) { flunk "No transport allowed" })
    compiler = AiWorkspace::Providers::XaiResponses
    error = AiWorkspace::Providers::XaiResponses::ProviderUnavailable
    assert_raises(error) { compiler.compile_reply(nil) }
    assert_raises(error) { adapter.generate_reply!(nil) }
    row = AiWorkspace::ReplyContextBuilder::Row.new(
      message_id: 123, speaker: "participant_1", text: "Review the scope.", truncated: false)
    bundle = AiWorkspace::ReplyContextBuilder::Bundle.new(
      version: AiWorkspace::ReplyContextBuilder::VERSION, rows: [row],
      source_ids: [123], characters: row.text.length)
    assert_raises(error) { compiler.compile_context_task(bundle, kind: "unsupported") }
    assert_raises(error) { adapter.generate_context_task!(bundle, kind: "unsupported") }
  end

  test "all six presets produce distinct trusted prompts without room context" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    expected_words = {
      "polish_clarity" => "Correct spelling, grammar",
      "professional_client_reply" => "professional reply to a client",
      "friendly" => "friendly, natural",
      "concise" => "Shorten the author's unsent draft",
      "translate_preserving_tone" => "Target language: Armenian",
      "technical_summary" => "technical information explicitly present"
    }

    expected_words.each do |preset_id, phrase|
      target_locale = preset_id == "translate_preserving_tone" ? "hy" : nil
      prepared = AiWorkspace::OwnDraftPreflight.new.prepare(
        actor: alice, room: room, draft_text: "Only my synthetic draft.",
        preset_id: preset_id, target_locale: target_locale, approved_preview: true)
      sent = nil
      adapter = AiWorkspace::Providers::XaiResponses.new(
        api_key: "xai-test-key-never-real",
        transport: ->(request) {
          sent = JSON.parse(request.body)
          FakeResponse.new("200", provider_response(text: "Safe suggestion"))
        })
      output = adapter.generate!(prepared)
      assert_equal "Safe suggestion", output.text
      assert_includes sent.fetch("input").first.fetch("content"), phrase
      assert_equal "Only my synthetic draft.", sent.fetch("input").last.fetch("content")
      assert_equal false, sent.fetch("store")
      assert_equal [], sent.fetch("tools")
      assert_equal 2, sent.fetch("input").size
      assert_equal({ "effort" => (%w[polish_clarity professional_client_reply].include?(preset_id) ? "low" : "none") }, sent.fetch("reasoning"))
    end
  end

  test "B02 professional Russian draft compiles exact request and receipt without live transport" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    draft = "по заказам сначала диагностика. по qa quantity=2 не попало в разрешенные параметры. причина в проде пока не ясна. пришлите обезличенный payload и шаги воспроизведения. цену и сроки после ревью. пятница только предложение по отчету."
    prepared = AiWorkspace::OwnDraftPreflight.new.prepare(actor: alice, room: room,
      draft_text: draft, preset_id: "professional_client_reply", approved_preview: true,
      writing_language: "ru", writing_tone: "professional")
    calls = 0
    adapter = AiWorkspace::Providers::XaiResponses.new(api_key: "xai-test-key-never-real",
      transport: ->(request) {
        calls += 1
        payload = JSON.parse(request.body)
        assert_equal "grok-4.3", payload.fetch("model")
        assert_equal({"effort" => "low"}, payload.fetch("reasoning"))
        assert_equal draft, payload.fetch("input").last.fetch("content")
        assert_includes payload.fetch("input").first.fetch("content"), "Russian"
        assert_includes payload.fetch("input").first.fetch("content"), "professional and businesslike"
        assert_includes payload.fetch("input").first.fetch("content"), "quote is a price estimate or quotation, not a textual citation"
        assert_includes payload.fetch("input").first.fetch("content"), "do not weaken an exclusive restriction into a mere sequence or heading"
        assert_equal false, payload.fetch("store")
        assert_equal [], payload.fetch("tools")
        response = JSON.parse(provider_response(text: "Сначала необходимо провести диагностику заказов."))
        response.fetch("output").unshift({ "type" => "reasoning",
          "encrypted_content" => "synthetic-opaque-reasoning-not-for-receipt" })
        FakeResponse.new("200", response.to_json)
      })
    result = adapter.generate!(prepared)
    assert_equal 1, calls
    assert_equal "low", result.request_metadata.fetch(:reasoning_effort)
    assert_equal 3, result.request_metadata.fetch(:prompt_version)
    assert_equal "Сначала необходимо провести диагностику заказов.", result.text
    assert_not_includes result.request_metadata.to_json, "synthetic-opaque-reasoning-not-for-receipt"
    assert_not_includes result.text, "synthetic-opaque-reasoning-not-for-receipt"
    compiled = AiWorkspace::Providers::XaiResponses.compile_own_draft(prepared)
    assert_equal compiled.fetch(:request_metadata), result.request_metadata
    assert_equal({ "effort" => "low" }, JSON.parse(compiled.fetch(:body)).fetch("reasoning"))
    assert_includes result.request_metadata.fetch(:system_instruction), "quote is a price estimate or quotation, not a textual citation"
    assert_includes result.request_metadata.fetch(:system_instruction), "do not weaken an exclusive restriction into a mere sequence or heading"
    assert_includes result.request_metadata.fetch(:system_instruction), "must remain a request, not a task or promise by the author"
    assert_equal result.request_metadata.fetch(:system_instruction),
      result.request_metadata.fetch(:prompt_sections).map { |part| part.fetch(:text) }.join(" ")
    assert_equal 162500, result.cost_in_usd_ticks
  end

  test "forged operations and locale cannot reach external transport" do
    calls = 0
    adapter = AiWorkspace::Providers::XaiResponses.new(
      api_key: "xai-test-key-never-real",
      transport: ->(_request) {
        calls += 1
        FakeResponse.new("200", provider_response)
      })
    wrong_operation = @prepared.dup
    wrong_operation.operation = "summarize"
    rogue_locale = @prepared.dup
    rogue_locale.target_locale = "ru"
    [wrong_operation, rogue_locale].each do |forged|
      assert_raises(AiWorkspace::Providers::XaiResponses::ProviderUnavailable) do
        adapter.generate!(forged)
      end
    end
    assert_equal 0, calls
  end

  test "invalid or missing key cannot reach transport" do
    [nil, "", "sk-pretend", "xai-short"].each do |key|
      assert_raises(AiWorkspace::Providers::XaiResponses::ProviderUnavailable) do
        AiWorkspace::Providers::XaiResponses.new(api_key: key)
      end
    end
  end

  test "rejects selected context and private identifiers before dispatch" do
    calls = 0
    adapter = AiWorkspace::Providers::XaiResponses.new(
      api_key: "xai-test-key-never-real",
      transport: ->(_request) { calls += 1; FakeResponse.new("200", provider_response) })
    forged = @prepared.dup
    forged.source = "selected_messages"
    assert_raises(AiWorkspace::Providers::XaiResponses::ProviderUnavailable) do
      adapter.generate!(forged)
    end
    flagged = @prepared.dup
    flagged.rows = [AiWorkspace::ContentPipeline::Row.new(
      source_id: nil, text: "My email is private@example.test", warnings: [])]
    assert_raises(AiWorkspace::Providers::XaiResponses::ProviderUnavailable) do
      adapter.generate!(flagged)
    end
    assert_equal 0, calls
  end

  test "fails closed for missing billing usage and non-complete responses" do
    bad = JSON.parse(provider_response)
    bad.delete("usage")
    incomplete = provider_response(status: "incomplete")
    large = provider_response(text: "a" * 5001)
    [bad.to_json, incomplete, large, "{broken"].each do |payload|
      adapter = AiWorkspace::Providers::XaiResponses.new(
        api_key: "xai-test-key-never-real",
        transport: ->(_request) { FakeResponse.new("200", payload) })
      assert_raises(AiWorkspace::Providers::XaiResponses::ProviderUnavailable) do
        adapter.generate!(@prepared)
      end
    end
  end

  test "failure diagnostics distinguish invalid payload from network timeout without leaking contents" do
    cases = [
      ["invalid_json", ->(_request) { FakeResponse.new("200", "{private malformed content") }],
      ["response_not_completed", ->(_request) { FakeResponse.new("200", provider_response(status: "incomplete")) }],
      ["read_timeout", ->(_request) { raise Net::ReadTimeout, "private transport content" }]
    ]
    cases.each do |reason, transport|
      adapter = AiWorkspace::Providers::XaiResponses.new(
        api_key: "xai-test-key-never-real", transport: transport)
      error = assert_raises(AiWorkspace::Providers::XaiResponses::ProviderUnavailable) do
        adapter.generate!(@prepared)
      end
      assert_equal reason, error.reason
      assert_nil error.http_status
      assert_equal "Provider unavailable.", error.message
    end
  end

  test "native open timeout before request is proven unsent; after request entry remains unknown" do
    klass = AiWorkspace::Providers::XaiResponses
    adapter = klass.new(api_key: "xai-test-key-never-real")
    starts = 0
    timeout = ->(*_args, **options, &_block) {
      starts += 1
      assert_equal 15, options.fetch(:open_timeout)
      raise Net::OpenTimeout
    }
    Net::HTTP.stub(:start, timeout) do
      error = assert_raises(klass::ProviderUnavailable) { adapter.generate!(@prepared) }
      assert_equal "connect_timeout", error.reason
      assert error.request_not_sent?
    end
    assert_equal 1, starts

    connection = Struct.new(:max_retries).new
    calls = 0
    connection.define_singleton_method(:request) do |_request|
      calls += 1
      raise Net::OpenTimeout
    end
    Net::HTTP.stub(:start, ->(*_args, **_options, &block) { block.call(connection) }) do
      error = assert_raises(klass::ProviderUnavailable) { adapter.generate!(@prepared) }
      assert_equal "connect_timeout", error.reason
      assert_not error.request_not_sent?
    end
    assert_equal 1, calls
    assert_equal 0, connection.max_retries

    injected = klass.new(api_key: "xai-test-key-never-real",
      transport: ->(_request) { raise Net::OpenTimeout })
    error = assert_raises(klass::ProviderUnavailable) { injected.generate!(@prepared) }
    assert_not error.request_not_sent?
  end

  test "fails closed for HTTP refusal and refuses silent auto retry" do
    calls = 0
    adapter = AiWorkspace::Providers::XaiResponses.new(
      api_key: "xai-test-key-never-real",
      transport: ->(_request) {
        calls += 1
        FakeResponse.new("429", '{"error":{"message":"Do not leak me"}}')
      })
    error = assert_raises(AiWorkspace::Providers::XaiResponses::ProviderUnavailable) do
      adapter.generate!(@prepared)
    end
    assert_equal "Provider unavailable.", error.message
    assert_equal "http_error", error.reason
    assert_equal 429, error.http_status
    assert_not_includes error.message, "Do not leak me"
    assert_equal 1, calls
  end
end
