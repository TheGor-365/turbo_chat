require "test_helper"

class RoomAiGenerationInputPreviewsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @url = room_ai_generation_input_preview_path(@room)
    @incoming = @room.messages.create!(user: @bob,
      body: "Which Rails signup form needs improvement?")
    AiConversationGoal.create!(room: @room, user: @alice,
      purpose: "Clarify project requirements", revision: 1, active: true)
  end

  def grant_context
    [@alice, @bob].each do |user|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
    end
  end

  test "only authenticated eligible members can obtain a preview" do
    post @url, params: { preview: { mode: "answer", draft_text: "",
      expected_goal_revision: 1 } }, as: :json
    assert_response :unauthorized
    sign_in @alice
    post room_ai_generation_input_preview_path(99_999_999),
      params: { preview: { mode: "beautify", draft_text: "Fix Rails." } }, as: :json
    assert_response :not_found
  end

  test "answer preview requires eligible incoming source and current goal, never dispatches provider or Send" do
    sign_in @alice
    payload = { preview: { mode: "answer", draft_text: "",
      expected_goal_revision: 1 } }
    post @url, params: payload, as: :json
    assert_response :unprocessable_entity
    assert_equal "invalid_or_stale_input", response.parsed_body.fetch("error")
    grant_context
    post @url, params: payload, as: :json
    assert_response :success
    result = response.parsed_body
    assert_equal "answer", result.fetch("mode")
    assert_equal [@incoming.id], result.fetch("source_ids")
    assert_equal "Clarify project requirements", result.fetch("goal_purpose")
    assert_equal "Which Rails signup form needs improvement?",
      result.fetch("sources").sole.fetch("text")
    effective = result.fetch("effective_plan")
    assert_equal "suggest_reply_for_human_review", effective.fetch("task")
    assert_equal "bounded_room_context", effective.dig("context", "policy")
    assert_equal "M#{@incoming.id}", effective.dig("context", "reply_to_ref")
    assert_equal false, effective.dig("context", "full_history_covered")
    envelope = effective.fetch("request_envelope")
    assert_equal 384, envelope.fetch("max_output_tokens")
    assert_equal false, envelope.fetch("pricing_verified")
    assert_nil envelope.fetch("estimated_cost_usd")
    assert_operator envelope.fetch("request_bytes"), :>, 0
    assert_nil effective.dig("context", "candidate_limit")
    assert_equal AiWorkspace::ReplyContextBuilder::CANDIDATE_BATCH_SIZE,
      effective.dig("context", "candidate_batch_size")
    assert_equal 1, effective.dig("context", "included")
    assert_equal "0.100000", effective.fetch("on_paid_request_reservation_usd")
    assert_nil effective.fetch("estimated_cost_usd")
    assert_equal false, effective.fetch("provider_called")
    assert_equal false, effective.fetch("budget_reserved")
    assert_equal true, effective.fetch("separate_manual_send_required")
    assert_equal false, result.fetch("provider_called")
    assert_equal false, result.fetch("budget_reserved")
    assert_equal false, result.fetch("message_sent")
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal 1, @room.messages.count

    AiConversationGoal.find_by!(room: @room, user: @alice).update!(revision: 2)
    post @url, params: payload, as: :json
    assert_response :unprocessable_entity
  end

  test "Answer preview separates saved base and temporary effective preferences without spending" do
    sign_in @alice
    grant_context
    active = AiRoomWritingPreference.create!(user: @alice, room: @room,
      profile_id: "business", writing_style: "professional_client_reply", language: "en", tone: "professional")
    before = active.attributes
    delta = { "writing_style" => "concise", "language" => "ru", "tone" => "warm" }
    base = { mode: "answer", draft_text: "", expected_goal_revision: 1 }
    post @url, params: { preview: base.merge(writing_overrides: delta) }, as: :json
    assert_response :success
    effective = response.parsed_body.fetch("effective_plan")
    assert_equal "room", effective.fetch("preference_origin")
    assert_equal delta, effective.fetch("writing_overrides")
    assert_equal "business", effective.dig("saved_writing_preferences", "profile_id")
    assert_equal({"profile_id" => nil, **delta}, effective.fetch("writing_preferences"))
    assert_equal before, active.reload.attributes
    assert_equal 0, AiUsageReservation.count
    assert_equal 1, @room.messages.count
    [nil, {}, {"writing_style" => "translate_preserving_tone"}].each do |bad|
      post @url, params: { preview: base.merge(writing_overrides: bad) }, as: :json
      assert_response :unprocessable_entity
    end
  end

  test "signed source controls actually recompile the chosen incoming reply target" do
    sign_in @alice
    grant_context
    newer = @room.messages.create!(user: @bob,
      body: "Can you send the landing page materials?")
    own = @room.messages.create!(user: @alice,
      body: "The design requirements are being reviewed.")
    base = { mode: "answer", draft_text: "", expected_goal_revision: 1 }
    post @url, params: { preview: base }, as: :json
    assert_response :success
    original = response.parsed_body
    assert_equal "M#{newer.id}", original.dig("effective_plan", "context", "reply_to_ref")
    token = original.fetch("source_token")
    assert token.is_a?(String)
    assert token.length > 30

    post @url, params: { preview: base.merge(source_token: token,
      selected_ids: [@incoming.id, own.id], reply_target_id: @incoming.id) }, as: :json
    assert_response :success
    chosen = response.parsed_body
    assert_equal [@incoming.id, own.id], chosen.fetch("source_ids")
    assert_equal "M#{@incoming.id}", chosen.dig("effective_plan", "context", "reply_to_ref")
    assert_equal false, chosen.fetch("provider_called")
    assert_equal 0, AiUsageReservation.count

    post @url, params: { preview: base.merge(source_token: token,
      selected_ids: [@incoming.id, own.id], reply_target_id: own.id) }, as: :json
    assert_response :unprocessable_entity
    assert_equal 3, @room.messages.count
  end

  test "beautify preview contains only author draft without peer consent or spending" do
    sign_in @alice
    post @url, params: { preview: { mode: "beautify",
      draft_text: "pls fix ruby on rails bug." } }, as: :json
    assert_response :success
    result = response.parsed_body
    assert_equal "beautify", result.fetch("mode")
    assert_equal "pls fix ruby on rails bug.", result.fetch("draft_preview")
    assert_equal [], result.fetch("sources")
    assert_equal "beautify_own_unsent_draft", result.dig("effective_plan", "task")
    assert_equal "own_draft_only", result.dig("effective_plan", "context", "policy")
    assert_equal 0, result.dig("effective_plan", "context", "included")
    assert_equal "system", result.dig("effective_plan", "preference_origin")

    assert_not_includes response.body, @incoming.body
    assert_equal 1, @room.messages.count
  end

  test "Beautify preflight reflects explicit one-shot preset and tone, with no provider spending" do
    sign_in @alice
    post @url, params: { preview: { mode: "beautify",
      draft_text: "Please check the Rails scope.",
      preset_id: "professional_client_reply",
      writing_language: "ru", writing_tone: "formal" } }, as: :json
    # Unsupported one-shot settings must never silently downgrade to defaults.
    assert_response :unprocessable_entity

    post @url, params: { preview: { mode: "beautify",
      draft_text: "Please check the Rails scope.",
      preset_id: "professional_client_reply",
      writing_language: "ru", writing_tone: "commercial" } }, as: :json
    assert_response :unprocessable_entity

    post @url, params: { preview: { mode: "beautify",
      draft_text: "Please check the Rails scope.",
      preset_id: "professional_client_reply",
      writing_language: "ru", writing_tone: "neutral" } }, as: :json
    assert_response :success
    effective = response.parsed_body.fetch("effective_plan")
    assert_equal "professional_client_reply", effective.dig("one_shot_options", "preset_id")
    assert_equal "ru", effective.dig("one_shot_options", "writing_language")
    assert_equal "neutral", effective.dig("one_shot_options", "writing_tone")
    prepared = AiWorkspace::OwnDraftPreflight.new.prepare(actor: @alice, room: @room,
      draft_text: "Please check the Rails scope.", preset_id: "professional_client_reply",
      writing_language: "ru", writing_tone: "neutral", approved_preview: true)
    compiled = AiWorkspace::Providers::XaiResponses.compile_own_draft(prepared)
    provider = effective.fetch("provider_request")
    assert_equal compiled.fetch(:model), provider.fetch("model")
    assert_equal compiled.fetch(:request_metadata).deep_stringify_keys, provider.fetch("request_metadata")
    assert_equal 3, provider.dig("request_metadata", "prompt_version")
    assert_equal "low", provider.dig("request_metadata", "reasoning_effort")
    assert_equal({ "effort" => "low" }, JSON.parse(compiled.fetch(:body)).fetch("reasoning"))
    assert_includes provider.dig("request_metadata", "system_instruction"), "quote is a price estimate or quotation, not a textual citation"
    assert_includes provider.dig("request_metadata", "system_instruction"), "do not weaken an exclusive restriction into a mere sequence or heading"
    assert_equal JSON.parse(compiled.fetch(:body)).fetch("input").first.fetch("content"),
      provider.dig("request_metadata", "system_instruction")
    assert_not_includes provider.to_json, "Please check the Rails scope."
    assert_not_includes provider.to_json, @incoming.body
    assert_not provider.key?("body")
    assert_equal %w[scope trust fidelity output task language tone],
      provider.dig("request_metadata", "prompt_sections").map { |part| part.fetch("id") }
    assert_equal provider.dig("request_metadata", "system_instruction"),
      provider.dig("request_metadata", "prompt_sections").map { |part| part.fetch("text") }.join(" ")
    assert_equal [], response.parsed_body.fetch("source_ids")
    assert_equal false, effective.fetch("provider_called")
    assert_equal 0, AiUsageReservation.count
    assert_equal 1, @room.messages.count
  end

  test "public working-copy preview is own draft only and requires current member and personal AI" do
    sign_in @alice
    room = Room.create!(name: "public-working-copy-preview")
    room.joinables.create!(user: @alice)
    room.joinables.create!(user: @bob)
    room.messages.create!(user: @bob, body: "Private-to-this-test history sentinel")
    url = room_ai_generation_input_preview_path(room)
    input = {mode: "beautify", working_copy: true, draft_text: "Edited working buffer.",
      preset_id: "concise", writing_language: "ru", writing_tone: "warm"}
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      post url, params: {preview: input}, as: :json
      assert_response :success
      data = response.parsed_body
      assert_equal input[:draft_text], data.fetch("draft_preview")
      assert_equal [], data.fetch("sources")
      assert_equal [], data.fetch("source_ids")
      assert_equal "own_draft_only", data.dig("effective_plan", "context", "policy")
      assert_equal false, data.fetch("provider_called")
      assert_equal false, data.fetch("budget_reserved")
      assert_not_includes response.body, "Private-to-this-test history sentinel"
      prepared = AiWorkspace::OwnDraftPreflight.new.prepare(actor: @alice, room: room,
        draft_text: input[:draft_text], preset_id: input[:preset_id],
        writing_language: input[:writing_language], writing_tone: input[:writing_tone], approved_preview: true)
      metadata = AiWorkspace::Providers::XaiResponses.compile_own_draft(prepared).fetch(:request_metadata)
      assert_equal metadata.deep_stringify_keys, data.dig("effective_plan", "provider_request", "request_metadata")
      post url, params: {preview: input.merge(contextual: true)}, as: :json
      assert_response :forbidden
      post url, params: {preview: input.merge(mode: "answer", draft_text: "", expected_goal_revision: 1)}, as: :json
      assert_response :forbidden
      post url, params: {preview: input.merge(source_token: "forged")}, as: :json
      assert_response :unprocessable_entity
      post url, params: {preview: input.except(:working_copy)}, as: :json
      assert_response :forbidden
      AiWorkspace::PersonalEnablement.write(actor: @alice, enabled: false, expected_revision: 0)
      post url, params: {preview: input}, as: :json
      assert_response :unprocessable_entity
      room.joinables.find_by!(user: @alice).destroy!
      post url, params: {preview: input}, as: :json
      assert_response :forbidden
    end
    assert_equal 1, room.messages.count
    assert_equal 0, AiUsageReservation.count
  end

  test "translation working copy preview compiles only explicit target without history or spend" do
    sign_in @alice
    public_room = Room.create!(name: "public-translation-preview")
    public_room.joinables.create!(user: @alice)
    public_room.joinables.create!(user: @bob)
    public_room.messages.create!(user: @bob, body: "Translation history sentinel")
    input = {mode: "beautify", working_copy: true, draft_text: "Review quantity validation.",
      preset_id: "translate_preserving_tone", target_locale: "es"}
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
        [@room, public_room].each do |room|
          post room_ai_generation_input_preview_path(room), params: {preview: input}, as: :json
          assert_response :success
          data = response.parsed_body
          assert_equal input[:draft_text], data.fetch("draft_preview")
          assert_equal [], data.fetch("sources")
          assert_equal [], data.fetch("source_ids")
          assert_equal "own_draft_only", data.dig("effective_plan", "context", "policy")
          %w[provider_called budget_reserved message_sent automatic_send_active].each do |key|
            assert_equal false, data.fetch(key)
          end
          options = data.dig("effective_plan", "one_shot_options")
          assert_equal "translate_preserving_tone", options.fetch("preset_id")
          assert_equal "es", options.fetch("target_locale")
          assert_nil options.fetch("writing_language")
          assert_nil options.fetch("writing_tone")
          prepared = AiWorkspace::OwnDraftPreflight.new.prepare(actor: @alice, room: room,
            draft_text: input[:draft_text], preset_id: input[:preset_id],
            target_locale: "es", approved_preview: true)
          metadata = AiWorkspace::Providers::XaiResponses.compile_own_draft(prepared).fetch(:request_metadata)
          assert_equal metadata.deep_stringify_keys, data.dig("effective_plan", "provider_request", "request_metadata")
          assert_not_includes response.body, "Translation history sentinel"
          assert_not_includes response.body, @incoming.body
        end
        [input.except(:target_locale), input.merge(target_locale: "xx"),
          input.merge(writing_language: "ru"), input.merge(writing_tone: nil),
          input.merge(contextual: true), input.except(:working_copy),
          input.merge(preset_id: "concise", writing_language: "ru", writing_tone: "warm")].each do |bad|
          post @url, params: {preview: bad}, as: :json
          assert_response :unprocessable_entity
        end
        public_room.joinables.find_by!(user: @alice).destroy!
        post room_ai_generation_input_preview_path(public_room), params: {preview: input}, as: :json
        assert_response :forbidden
      end
    end
  end

  test "tampered payload, nonempty answer and missing draft are denied" do
    sign_in @alice
    grant_context
    [
      { mode: "auto_reply", draft_text: "" },
      { mode: "answer", draft_text: "Do not replace my draft", expected_goal_revision: 1 },
      { mode: "beautify", draft_text: "" },
      { mode: "beautify", draft_text: "hi", provider: "xai" },
      { mode: "answer", draft_text: "", expected_goal_revision: 999 }
    ].each do |bad|
      post @url, params: { preview: bad }, as: :json
      assert_response :unprocessable_entity
    end
    assert_equal 1, @room.messages.count
  end
  test "free canonical Answer preview issues a separate exact historical source receipt and rejects drift" do
    sign_in @alice
    grant_context
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Clarify requirements without approving a price or deadline.")
    18.times do |i|
      @room.messages.create!(user: @bob, body: "Weather forecast checkpoint #{i}.")
    end
    own = @room.messages.create!(user: @alice, body: "Scope and timeline remain unconfirmed.")
    base = { mode: "answer", draft_text: "", expected_goal_revision: 1,
      goal_source: "room_instructions" }
    assert_no_difference ["AiUsageReservation.count", "Message.count"] do
      post @url, params: { preview: base }, as: :json
      assert_response :success
      assert_not_includes response.parsed_body.fetch("source_ids"), @incoming.id
      selection = base.merge(selected_ids: [own.id, @incoming.id], reply_target_id: @incoming.id)
      post @url, params: { preview: selection }, as: :json
      assert_response :success
      data = response.parsed_body
      assert_equal [@incoming.id, own.id], data.fetch("source_ids")
      assert_equal [@incoming.body, own.body], data.fetch("sources").map { |row| row.fetch("text") }
      assert_equal "M#{@incoming.id}", data.dig("effective_plan", "context", "reply_to_ref")
      assert_equal false, data.fetch("provider_called")
      assert_equal false, data.fetch("budget_reserved")
      assert_equal false, data.fetch("message_sent")
      assert data.fetch("prepared_review_token").present?
      token = data.fetch("source_token")
      assert AiWorkspace::SourceSelection.explicit_token?(token)
      post @url, params: { preview: selection.merge(source_token: token) }, as: :json
      assert_response :success
      assert_equal [@incoming.id, own.id], response.parsed_body.fetch("source_ids")
      post @url, params: { preview: selection.merge(source_token: token,
        selected_ids: [@incoming.id]) }, as: :json
      assert_response :unprocessable_entity
      summary = AiWorkspace::ConversationExtractiveSummaryV1.new.call(room: @room, actor: @alice)
      post @url, params: { preview: selection.merge(source_token: summary.fetch(:review_token)) }, as: :json
      assert_response :unprocessable_entity
      @incoming.update_columns(body: "Rails signup scope changed; no deadline approved.")
      post @url, params: { preview: selection.merge(source_token: token) }, as: :json
      assert_response :unprocessable_entity
    end
  end

  test "free explicit historical preview resolves latest selected incoming even with newer own message" do
    sign_in @alice
    grant_context
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Confirm evidence before agreeing to changes.")
    older = @incoming
    newer = @room.messages.create!(user: @bob, body: "Checkout scope remains unconfirmed.")
    own = @room.messages.create!(user: @alice, body: "No deadline has been approved.")
    base = { mode: "answer", draft_text: "", expected_goal_revision: 1,
      goal_source: "room_instructions", selected_ids: [own.id, older.id, newer.id] }
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      post @url, params: { preview: base }, as: :json
      assert_response :success
      result = response.parsed_body
      assert_equal [older.id, newer.id, own.id], result.fetch("source_ids")
      assert_equal "M#{newer.id}", result.dig("effective_plan", "context", "reply_to_ref")
      token = result.fetch("source_token")
      assert result.fetch("prepared_review_token").present?
      post @url, params: { preview: base.merge(source_token: token) }, as: :json
      assert_response :unprocessable_entity
      post @url, params: { preview: base.merge(source_token: token, reply_target_id: newer.id) }, as: :json
      assert_response :success
      assert_equal "M#{newer.id}", response.parsed_body.dig("effective_plan", "context", "reply_to_ref")
      post @url, params: { preview: base.merge(selected_ids: [own.id]) }, as: :json
      assert_response :unprocessable_entity
    end
  end
  test "free compiled M and K capacity reports exact packed counts without spend or widening" do
    sign_in @alice
    grant_context
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Clarify the staging scope before confirming a deadline.")
    service = AiWorkspace::KnowledgeAssets.new
    short = service.create!(room: @room, actor: @bob,
      text: "Staging only. Production deployment remains unapproved.")
    short = service.share!(room: @room, actor: @bob, id: short.id,
      expected_revision: short.lock_version, confirmed: true)
    long = service.create!(room: @room, actor: @bob,
      text: ("Staging validation. " * 119).strip)
    long = service.share!(room: @room, actor: @bob, id: long.id,
      expected_revision: long.lock_version, confirmed: true)
    base = { mode: "answer", draft_text: "", expected_goal_revision: 1,
      goal_source: "room_instructions", selected_ids: [@incoming.id] }
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      post @url, params: {preview: base.merge(knowledge_ids: [short.id])}, as: :json
      assert_response :success
      data = response.parsed_body
      capacity = data.dig("effective_plan", "context", "capacity")
      m = data.fetch("sources").sum { |row| row.fetch("text").length }
      k = data.fetch("knowledge_sources").sum { |row| row.fetch("text").length }
      assert_equal({"policy" => "bounded_m_k_v1", "message_sources" => 1,
        "knowledge_sources" => 1, "message_characters" => m,
        "knowledge_characters" => k, "used_sources" => 2, "used_characters" => m + k,
        "max_sources" => 16, "max_characters" => 2400, "remaining_sources" => 14,
        "remaining_characters" => 2400 - m - k}, capacity)
      assert_equal false, data.fetch("provider_called")
      assert_equal false, data.fetch("budget_reserved")
      post @url, params: {preview: base.merge(knowledge_ids: [long.id])}, as: :json
      assert_response :unprocessable_entity
      assert_equal({"error" => "context_capacity_exceeded"}, response.parsed_body)
      # K-only overflow is classified only after the shared inventory is
      # authorized and stable; no rejected-source counts or text are exposed.
      post @url, params: {preview: base.merge(knowledge_ids: [short.id, long.id])}, as: :json
      assert_response :unprocessable_entity
      assert_equal({"error" => "context_capacity_exceeded"}, response.parsed_body)
      service.revoke!(room: @room, actor: @bob, id: short.id,
        expected_revision: short.lock_version)
      post @url, params: {preview: base.merge(knowledge_ids: [short.id, long.id])}, as: :json
      assert_response :unprocessable_entity
      assert_equal({"error" => "invalid_or_stale_input"}, response.parsed_body)
    end
  end


  test "contextual Beautify capacity counts Unicode characters at exact combined boundary" do
    sign_in @alice
    grant_context
    service = AiWorkspace::KnowledgeAssets.new
    remaining = AiWorkspace::ReplyContextBuilder::MAX_CONTEXT_CHARS - @incoming.body.length
    phrase = "Проверка только на стенде. "
    exact_text = (phrase * (remaining / phrase.length + 2))[0, remaining - 1] + "."
    assert_equal remaining, exact_text.length
    assert_operator exact_text.bytesize, :>, exact_text.length
    exact = service.create!(room: @room, actor: @bob, text: exact_text)
    exact = service.share!(room: @room, actor: @bob, id: exact.id,
      expected_revision: exact.lock_version, confirmed: true)
    over = service.create!(room: @room, actor: @bob, text: exact_text + "x")
    over = service.share!(room: @room, actor: @bob, id: over.id,
      expected_revision: over.lock_version, confirmed: true)
    base = {mode: "beautify", contextual: true,
      draft_text: "Review the Rails signup form on staging; production is unapproved.",
      preset_id: "concise", writing_language: "en", writing_tone: "professional",
      selected_ids: [@incoming.id]}
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          post @url, params: {preview: base.merge(knowledge_ids: [exact.id])}, as: :json
          assert_response :success
          data = response.parsed_body
          assert_equal "ready", data.fetch("context_status")
          assert_equal [@incoming.id], data.fetch("source_ids")
          assert_equal exact_text, data.fetch("knowledge_sources").sole.fetch("text")
          capacity = data.dig("effective_plan", "context", "capacity")
          assert_equal({"policy" => "bounded_m_k_v1", "message_sources" => 1,
            "knowledge_sources" => 1, "message_characters" => @incoming.body.length,
            "knowledge_characters" => remaining, "used_sources" => 2, "used_characters" => 2400,
            "max_sources" => 16, "max_characters" => 2400, "remaining_sources" => 14,
            "remaining_characters" => 0}, capacity)
          %w[provider_called budget_reserved message_sent automatic_send_active].each do |key|
            assert_equal false, data.fetch(key)
          end
          post @url, params: {preview: base.merge(knowledge_ids: [over.id])}, as: :json
          assert_response :unprocessable_entity
          assert_equal({"error" => "context_capacity_exceeded"}, response.parsed_body)
          service.revoke!(room: @room, actor: @bob, id: exact.id,
            expected_revision: exact.lock_version)
          post @url, params: {preview: base.merge(knowledge_ids: [exact.id])}, as: :json
          assert_response :unprocessable_entity
          assert_equal({"error" => "invalid_or_stale_input"}, response.parsed_body)
          post @url, params: {preview: base.except(:contextual, :selected_ids)}, as: :json
          assert_response :success
          assert_not response.parsed_body.fetch("effective_plan").fetch("context").key?("capacity")
        end
      end
    end
  end

  test "free Answer permits exactly sixteen combined sources and refuses a seventeenth" do
    sign_in @alice
    grant_context
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Confirm staging evidence before approving implementation.")
    additional = Array.new(15) do |i|
      @room.messages.create!(user: @bob, body: "Staging validation checkpoint #{i + 1}.")
    end
    ids = [@incoming.id] + additional.map(&:id)
    service = AiWorkspace::KnowledgeAssets.new
    knowledge = service.create!(room: @room, actor: @bob, text: "Production not approved.")
    knowledge = service.share!(room: @room, actor: @bob, id: knowledge.id,
      expected_revision: knowledge.lock_version, confirmed: true)
    base = {mode: "answer", draft_text: "", expected_goal_revision: 1,
      goal_source: "room_instructions", knowledge_ids: [knowledge.id]}
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      post @url, params: {preview: base.merge(selected_ids: ids.first(15))}, as: :json
      assert_response :success
      data = response.parsed_body
      assert_equal ids.first(15), data.fetch("source_ids")
      capacity = data.dig("effective_plan", "context", "capacity")
      assert_equal 15, capacity.fetch("message_sources")
      assert_equal 1, capacity.fetch("knowledge_sources")
      assert_equal 16, capacity.fetch("used_sources")
      assert_equal 0, capacity.fetch("remaining_sources")
      assert_operator capacity.fetch("remaining_characters"), :>, 0
      post @url, params: {preview: base.merge(selected_ids: ids)}, as: :json
      assert_response :unprocessable_entity
      assert_equal({"error" => "context_capacity_exceeded"}, response.parsed_body)
    end
  end

end
