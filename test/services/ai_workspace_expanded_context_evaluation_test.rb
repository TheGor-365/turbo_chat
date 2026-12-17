# frozen_string_literal: true

require "test_helper"
require "minitest/mock"
require "securerandom"
require "active_support/testing/constant_stubbing"

# C1/T5 offline experiment. Only synthetic fixture messages; no provider
# instance, network request, receipt, reservation or Send. Rails process-
# isolated tests temporarily substitute candidate CHARACTER ceilings.
# This is NOT a tokenizer, semantic model evaluation or runtime activation.
class AiWorkspaceExpandedContextEvaluationTest < ActiveSupport::TestCase
  include ActiveSupport::Testing::ConstantStubbing

  CANDIDATES = [2_400, 8_000, 16_000, 32_000].freeze
  FACTS = {
    en: [
      "POST /orders returns HTTP 422 when quantity is absent.",
      "The PostgreSQL schema migration is NOT approved.",
      "Acceptance requires server-side positive quantity validation.",
      "The proposed estimate is 125 USD, not an agreed quote.",
      "Friday is a proposed date, not a delivery commitment.",
      "The customer excluded payment integration from scope.",
      "A reproducible regression test is required before review.",
      "Production deployment is NOT authorized."
    ],
    ru: [
      "POST /orders возвращает HTTP 422 при отсутствии quantity.",
      "Миграция схемы PostgreSQL НЕ согласована.",
      "Критерий приёмки: проверка положительного количества на сервере.",
      "Предварительная оценка 125 USD, цена НЕ согласована.",
      "Пятница предложена, срок сдачи НЕ подтверждён.",
      "Интеграция платежей исключена из объёма работ.",
      "Перед проверкой нужен воспроизводимый регрессионный тест.",
      "Развёртывание в production НЕ разрешено."
    ]
  }.freeze

  test "ASCII-heavy synthetic history measures all candidate ceilings using actual transport compilers" do
    evaluate(:en, "Review the checkout investigation. Record the evidence without assuming agreement. ")
  end

  test "Cyrillic-heavy synthetic history measures encoding overhead and rejects oversized wire requests" do
    evaluate(:ru, "Проверяем проблему оформления заказа. Фиксируем результаты, не предполагая согласования. ")
  end

  # The earlier candidate-ceiling experiment predates combined M/K/I.
  # This case measures the actual complete compiler payload at the CURRENT
  # bounds, with real authorized fixtures, without rerunning that experiment.
  test "full mixed history knowledge instruction and draft measure whole wire and explicit scenario" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob], "private_#{[alice.id, bob.id].sort.join('_')}")
    [alice, bob].each do |author|
      AiRoomContextConsent.find_or_initialize_by(room: room, user: author).grant!
    end
    text = ->(phrase, length) { (phrase * ((length + phrase.length - 1) / phrase.length))[0, length].strip }
    source = room.messages.create!(user: bob, body: text.call(
      "Два сценария checkout: проверка количества; production НЕ согласован. ", 1150))
    assets = AiWorkspace::KnowledgeAssets.new
    asset = assets.create!(room: room, actor: bob, text: text.call(
      "Оценка 125 USD предварительная; платежи исключены из объёма работ. ", 1150))
    asset = assets.share!(room: room, actor: bob, id: asset.id,
      expected_revision: asset.lock_version, confirmed: true)
    instruction = room.ai_instruction_revisions.create!(editor: alice, revision_number: 1,
      content: text.call("Сохраняй отрицания, суммы и ограничения; не обещай сдачу без согласования. ", 1190))
    draft = text.call("Уточните два сценария checkout. Дата сдачи пока НЕ согласована. ", 4950)
    prepared = AiWorkspace::OwnDraftPreflight.new.prepare(actor: alice, room: room,
      draft_text: draft, preset_id: "polish_clarity", approved_preview: true)
    provider = AiWorkspace::Providers::XaiResponses
    calculator = AiWorkspace::ProviderRequestEnvelope
    reports = []
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      snapshot = AiWorkspace::ContextualDraftPreflight.new.prepare(actor: alice, room: room,
        prepared: prepared, selected_ids: [source.id], knowledge_ids: [asset.id],
        instruction_revision: instruction.revision_number)
      # The orchestrator is the signed-selection path, not the free HTTP
      # resolver that creates a receipt for bare IDs. Issue the exact local
      # receipt before preparing Answer, retaining the production gate.
      access = AiWorkspace::RoomContextAccess.new
      selected = AiWorkspace::ReplyContextBuilder.new(access: access).build_selected(
        room: room, actor: alice, selected_ids: [source.id])
      token = AiWorkspace::SourceSelection.issue_explicit!(room: room, actor: alice,
        bundle: selected, hint: "", access: access)
      request = AiWorkspace::GenerationOrchestrator::Request.new(mode: "answer", actor: alice,
        room: room, request_id: SecureRandom.uuid, draft_text: "", confirmed: "1",
        expected_goal_revision: 1, goal_source: "room_instructions",
        source_token: token, selected_ids: [source.id], knowledge_ids: [asset.id],
        reply_target_id: source.id)
      plan = AiWorkspace::GenerationOrchestrator.new.prepare(request: request)
      input = AiWorkspace::GenerationInputContract.build!(plan: plan, request: request)
      calls = {
        answer: provider.compile_answer(input),
        contextual_beautify: provider.compile_contextual_draft(prepared, bundle: snapshot.bundle,
          room_id: room.id, actor_id: alice.id, knowledge: snapshot.knowledge,
          room_instruction: snapshot.room_instruction)
      }
      calls.each do |mode, compiled|
        raw = compiled.fetch(:body)
        payload = JSON.parse(raw)
        user = JSON.parse(payload.fetch("input").last.fetch("content"))
        assert_includes raw, "M#{source.id}"
        assert_includes raw, "K#{asset.id}"
        assert_equal asset.body, user.fetch("knowledge_sources").sole.fetch("text")
        assert_includes raw, instruction.content
        assert_includes raw, prepared.rows.first.text if mode == :contextual_beautify
        assert_equal "none", payload.dig("reasoning", "effort")
        # Deliberately supplied synthetic count; it is not a measured token
        # count. The exact whole-body wire measurement is real.
        report = calculator.capacity_scenario!(body: raw, expected_model: compiled.fetch(:model),
          body_sha256: Digest::SHA256.hexdigest(raw), content_tokens: 64_000, framing_tokens: 256)
        assert_equal raw.bytesize, report.fetch(:wire_bytes)
        assert_operator report.fetch(:wire_headroom_bytes), :>, 0
        assert_equal false, report.fetch(:tokenization_verified)
        assert_equal false, report.fetch(:expanded_context_authorized)
        reports << report.merge(mode: mode, synthetic_counts: true)
      end
    end
    puts "C1_T5_WHOLE_PAYLOAD_SCENARIO #{JSON.generate(reports)}"
  end

  private

  def evaluate(locale, filler)
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    [alice, bob].each do |user|
      AiRoomContextConsent.find_or_initialize_by(room: room, user: user).grant!
    end
    facts = FACTS.fetch(locale)
    sources = facts.map do |fact|
      segment = (filler * 100)[0, 1_900]
      text = segment + "\n" + fact + "\n" + segment
      room.messages.create!(user: bob, body: text)
    end
    instruction_text = (filler * 100)[0, 1_190].strip
    RoomAiInstructionRevision.create!(room: room, editor: alice,
      revision_number: 1, content: instruction_text)
    instruction = AiWorkspace::RoomInstructionContextV1.load!(room: room, actor: alice)
    draft = (filler * 100)[0, 4_950].strip
    prepared = AiWorkspace::OwnDraftPreflight.new.prepare(actor: alice, room: room,
      draft_text: draft, preset_id: "polish_clarity", approved_preview: true)
    hint = (filler * 100)[0, 690].strip
    request = AiWorkspace::GenerationOrchestrator::Request.new(
      mode: "answer", actor: alice, room: room, request_id: SecureRandom.uuid,
      draft_text: "", confirmed: "1", expected_goal_revision: 1,
      goal_source: "room_instructions", hint: hint)
    builder = AiWorkspace::ReplyContextBuilder
    provider = AiWorkspace::Providers::XaiResponses
    envelope = AiWorkspace::ProviderRequestEnvelope
    reports = []
    expanded_bundle = nil
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      CANDIDATES.each do |cap|
        stub_const(builder, :MAX_CONTEXT_CHARS, cap) do
          stub_const(builder, :MAX_MESSAGE_CHARS, [cap, Message::MAX_BODY_LENGTH].min) do
            plan = AiWorkspace::GenerationOrchestrator.new.prepare(request: request)
            bundle = plan.prepared
            expanded_bundle = bundle
            assert_operator bundle.characters, :<=, cap
            assert_empty bundle.source_ids - sources.map(&:id)
            assert_equal bundle.rows.sum { |row| row.text.length }, bundle.characters
            included = facts.count { |fact| bundle.rows.any? { |row| row.text.include?(fact) } }
            compiled = AiWorkspace::GenerationInputContract.build!(plan: plan, request: request)
            calls = {
              answer: -> { provider.compile_answer(compiled) },
              reply: -> { provider.compile_reply(bundle, hint: hint, room_instruction: instruction) },
              client_brief: -> { provider.compile_context_task(bundle, kind: "client_brief",
                hint: hint, room_instruction: instruction) },
              contextual_beautify: -> { provider.compile_contextual_draft(prepared,
                bundle: bundle, room_id: room.id, actor_id: alice.id) }
            }
            calls.each do |mode, compile|
              reports << measure(compile, envelope).merge(
                locale: locale, mode: mode, candidate_chars: cap,
                actual_context_chars: bundle.characters, source_count: bundle.rows.size,
                complete_sources: bundle.rows.count { |row| !row.truncated },
                omitted_sources: bundle.omitted,
                retained_fact_count: included, total_facts: facts.size)
            end
          end
        end
      end
      # Candidate constants must be restored, and no expanded bundle can
      # pass the normal Reply compiler using its actual character count.
      assert_equal 2_400, builder::MAX_CONTEXT_CHARS
      assert_equal 2_400, builder::MAX_MESSAGE_CHARS
      assert_raises(provider::ProviderUnavailable) { provider.compile_reply(expanded_bundle) }
      assert_operator builder.new.build(room: room, actor: alice).characters, :<=, 2_400
    end
    assert reports.select { |row| row[:candidate_chars] == 2_400 }.all? { |row| row[:wire_accepted] }
    assert reports.select { |row| row[:candidate_chars] == 32_000 }.all? { |row| row[:retained_fact_count] == facts.size }
    assert reports.select { |row| row[:candidate_chars] == 2_400 }.all? { |row| row[:retained_fact_count] < facts.size }
    if locale == :ru
      assert reports.any? { |row| row[:candidate_chars] == 32_000 && !row[:wire_accepted] }
    end
    # Aggregate metrics only; never print prompts, user content or keys.
    puts "C1_T5_OFFLINE_EVALUATION #{JSON.generate(reports)}"
  end

  def measure(compile, envelope)
    original = envelope.method(:inspect!)
    measured = nil
    capture = lambda do |body:, expected_model:|
      payload = JSON.parse(body)
      assert_equal false, payload.fetch("store")
      assert_equal [], payload.fetch("tools")
      assert_equal "none", payload.dig("reasoning", "effort")
      bytes = payload.fetch("input").sum { |row| row.fetch("content").bytesize }
      proxy = bytes + envelope::FRAME_TOKEN_ALLOWANCE
      measured = { wire_bytes: body.bytesize, input_content_bytes: bytes,
        input_token_proxy_not_tokenizer: proxy, output_tokens_cap: payload.fetch("max_output_tokens"),
        illustrative_ticks_not_quote: AiWorkspace::PublishedXaiTariff.scenario!(
          input_tokens: proxy, output_tokens: payload.fetch("max_output_tokens")),
        reserve_ticks: AiWorkspace::PostgresUsageLedger::REQUEST_TICKS }
      original.call(body: body, expected_model: expected_model)
    end
    accepted = false
    envelope.stub(:inspect!, capture) do
      begin
        result = compile.call
        accepted = true
        assert_equal false, result.fetch(:request_envelope).fetch(:expanded_context_authorized)
        assert_equal false, result.fetch(:request_envelope).fetch(:pricing_verified)
        assert_equal measured.fetch(:wire_bytes), result.fetch(:body).bytesize
      rescue AiWorkspace::Providers::XaiResponses::ProviderUnavailable => error
        assert_equal "invalid_request_envelope", error.reason
        assert error.request_not_sent?
      end
    end
    assert measured, "compiler did not reach exact wire guard"
    assert_equal measured.fetch(:wire_bytes) <= envelope::MAX_REQUEST_BYTES, accepted
    measured.merge(wire_accepted: accepted, tokenization_verified: false,
      provider_called: false, budget_reserved: false)
  end
end
