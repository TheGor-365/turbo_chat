require "test_helper"
require_relative "../support/prepared_answer_review_fixture"

class RoomAiAnswersControllerTest < ActionDispatch::IntegrationTest
  include PreparedAnswerReviewFixture
  include Devise::Test::IntegrationHelpers

  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @url = generate_room_ai_answer_path(@room)
    @payload = { answer: { confirmed: "1", draft_text: "",
      expected_goal_revision: 1, goal_source: "room_instructions",
      request_id: SecureRandom.uuid } }
  end

  def reviewed_answer(payload = @payload)
    answer = payload.fetch(:answer)
    post room_ai_generation_input_preview_path(@room), params: {preview:
      answer.except(:confirmed, :request_id, :prepared_review_token).merge(mode: "answer")}, as: :json
    assert_response :success
    data = response.parsed_body
    assert_equal false, data.fetch("provider_called")
    assert_equal false, data.fetch("budget_reserved")
    {answer: answer.merge(request_id: data.fetch("prepared_request_id"),
      prepared_review_token: data.fetch("prepared_review_token"))}
  end

  test "endpoint rejects absent and blank prepared review before service" do
    sign_in @alice
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:new, -> { flunk "Must not instantiate generation" }) do
        assert_no_difference ["AiUsageReservation.count", "Message.count"] do
          post @url, params: @payload, as: :json
          assert_response :unprocessable_entity
          post @url, params: {answer: @payload.fetch(:answer).merge(prepared_review_token: " ")}, as: :json
          assert_response :unprocessable_entity
        end
      end
    end
  end

  test "endpoint rejects malformed and oversized prepared review before service" do
    sign_in @alice
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:new, -> { flunk "Must not instantiate generation" }) do
        assert_no_difference ["AiUsageReservation.count", "Message.count"] do
          [{token: "forged"}, "x" * 4097].each do |token|
            post @url, params: {answer: @payload.fetch(:answer).merge(prepared_review_token: token)}, as: :json
            assert_response :unprocessable_entity
          end
        end
      end
    end
  end

  test "endpoint rejects anonymous and disabled mode without attempting payment" do
    post @url, params: @payload, as: :json
    assert_response :unauthorized
    sign_in @alice
    post @url, params: @payload, as: :json
    assert_response :service_unavailable
    assert_equal "ai_not_enabled", response.parsed_body.fetch("error")
  end

  test "malformed and extra generation fields fail closed" do
    sign_in @alice
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      # The route enforces a hard 2/min throttle; stay below it to verify
      # payload rejection rather than exercising the throttle itself.
      [ { confirmed: "0" }, { arbitrary_prompt: "override system" } ].each do |extra|
        post @url, params: { answer: @payload.fetch(:answer).merge(prepared_review_token: "fixture-shape-only").merge(extra) }, as: :json
        assert_response :unprocessable_entity
      end
    end
  end

  test "synthetic Answer delta preserves profile for language-only override and signed proof" do
    sign_in @alice
    @room.messages.create!(user: @bob, body: "POST /orders returns 422.")
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Ask for reproducible validation evidence.")
    [@alice, @bob].each do |person|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: person).grant!
    end
    active = AiRoomWritingPreference.create!(user: @alice, room: @room,
      profile_id: "business", writing_style: "professional_client_reply", language: "en", tone: "professional")
    before = active.attributes
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        post @url, params: reviewed_answer(answer: @payload.fetch(:answer).merge(writing_overrides: { language: "ru" })), as: :json
      end
    end
    assert_response :success
    data = response.parsed_body
    assert_equal "business", data.dig("generation_details", "profile_id")
    assert_equal "ru", data.dig("generation_details", "writing_language")
    assert_equal({"language" => "ru"}, data.dig("generation_details", "writing_overrides"))
    assert_equal false, data.fetch("provider_called")
    assert_equal before, active.reload.attributes
    assert_equal 1, @room.messages.count
    assert_equal 0, AiUsageReservation.count
    args = {token: data.fetch("provenance_token"), actor: @alice, room: @room, source_text: data.fetch("text")}
    assert AiWorkspace::DraftProvenance.valid?(**args)
    AiRoomContextConsent.find_by!(room: @room, user: @bob).revoke!
    refute AiWorkspace::DraftProvenance.valid?(**args)
  end

  test "explicit malformed Answer override is rejected before generation" do
    sign_in @alice
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:new, -> { flunk "must not instantiate generation" }) do
        [nil, {"profile_id" => "business"}].each do |delta|
          post @url, params: { answer: @payload.fetch(:answer).merge(prepared_review_token: "fixture-shape-only", writing_overrides: delta) }, as: :json
          assert_response :unprocessable_entity
        end
      end
    end
    assert_equal 0, AiUsageReservation.count
  end

  test "signed Answer review binds actual transport, rejects drift and prevents paid replay" do
    sign_in @alice
    @room.messages.create!(user: @bob, body: "Quantity 2 disappears after parameter filtering. The production root cause is unconfirmed.")
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Request reproducible QA evidence before implementing changes.")
    [@alice, @bob].each do |person|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: person).grant!
    end
    preview = { mode: "answer", draft_text: "", expected_goal_revision: 1,
      goal_source: "room_instructions", writing_overrides: { language: "en" } }
    assert_no_difference ["AiUsageReservation.count", "Message.count"] do
      post room_ai_generation_input_preview_path(@room), params: { preview: preview }, as: :json
      assert_response :success
    end
    data = response.parsed_body
    token = data.fetch("prepared_review_token")
    request_id = data.fetch("prepared_request_id")
    args = @payload.fetch(:answer).merge(request_id: request_id,
      prepared_review_token: token, writing_overrides: { language: "en" })
    review_request = AiWorkspace::GenerationOrchestrator::Request.new(
      mode: "answer", actor: @alice, room: @room, draft_text: "",
      request_id: request_id, confirmed: "1", goal_source: "room_instructions",
      expected_goal_revision: 1, writing_overrides: { "language" => "en" })
    plan = AiWorkspace::GenerationOrchestrator.new(access: AiWorkspace::RoomContextAccess::Independent.new)
      .prepare(request: review_request)
    compiled = AiWorkspace::GenerationInputContract.build!(plan: plan, request: review_request)
    expected_body = AiWorkspace::Providers::XaiResponses.compile_answer(compiled).fetch(:body)
    bodies = []
    response_body = JSON.generate(status: "completed", model: "grok-4.3",
      output: [{ type: "message", role: "assistant", content: [{
        type: "output_text", text: "Please document the quantity validation findings before implementation."
      }] }], usage: { input_tokens: 200, output_tokens: 30, cost_in_usd_ticks: 5_000_000 })
    provider = AiWorkspace::Providers::XaiResponses.new(api_key: "xai-fixture-not-a-real-key",
      transport: ->(request) {
        bodies << request.body
        Struct.new(:code, :body).new("200", response_body)
      })
    generation = AiWorkspace::AnswerGeneration.new(provider_factory: ->(_key) { provider })
    previous_key = ENV["XAI_API_KEY"]
    begin
      ENV["XAI_API_KEY"] = "xai-fixture-not-a-real-key"
      AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
        AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, false) do
          AiWorkspace::AnswerGeneration.stub(:new, -> { generation }) do
            assert_no_difference ["AiUsageReservation.count", "Message.count"] do
              post @url, params: { answer: args.merge(writing_overrides: { language: "ru" }) }, as: :json
              assert_response :unprocessable_entity
            end
            assert_empty bodies
            assert_no_difference "Message.count" do
              assert_difference "AiUsageReservation.count", 1 do
                post @url, params: { answer: args }, as: :json
                assert_response :success
              end
            end
            assert_equal [expected_body], bodies
            row = AiUsageReservation.find_by!(user: @alice, room: @room, purpose: "contextual_answer")
            assert_equal "settled", row.state
            assert_equal 5_000_000, row.actual_ticks
            assert_equal false, response.parsed_body.fetch("message_sent")
            assert_no_difference ["AiUsageReservation.count", "Message.count"] do
              assert_raises(AiWorkspace::Errors::BudgetExceeded) do
                generation.call(actor: @alice, room: @room, request_id: request_id,
                  expected_goal_revision: 1, confirmed: "1",
                  writing_overrides: { "language" => "en" }, prepared_review_token: token)
              end
            end
            assert_equal [expected_body], bodies
          end
        end
      end
    ensure
      ENV["XAI_API_KEY"] = previous_key
    end
  end

  test "one explicit paid request returns only editable suggestion and signed proof" do
    sign_in @alice
    @room.messages.create!(user: @bob, body: "Please provide a Rails validation log.")
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Ask for validation evidence")
    [@alice, @bob].each do |person|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: person).grant!
    end
    request = AiWorkspace::GenerationOrchestrator::Request.new(
      mode: "answer", actor: @alice, room: @room, draft_text: "",
      request_id: @payload.fetch(:answer).fetch(:request_id),
      confirmed: "1", goal_source: "room_instructions", expected_goal_revision: 1)
    plan = AiWorkspace::GenerationOrchestrator.new.prepare(request: request)
    input = AiWorkspace::GenerationInputContract.build!(plan: plan, request: request)
    expected = AiWorkspace::AnswerGeneration::Result.new(
      text: "Could you provide the Rails validation log?",
      model: "grok-4.3", cost_ticks: 12_345_678,
      source_ids: plan.source_ids, goal_revision: 1,
      request_id: request.request_id, fingerprint: input.fingerprint)
    fake = Object.new
    fake.define_singleton_method(:call) { |**_args| expected }
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:new, -> { fake }) do
        post @url, params: {answer: @payload.fetch(:answer).merge(
          prepared_review_token: answer_review_token(request, input))}, as: :json
      end
    end
    assert_response :success
    data = response.parsed_body
    assert_equal "answer", data.fetch("mode")
    assert_equal expected.text, data.fetch("text")
    assert_equal "0.001235", data.fetch("cost_usd")
    assert_equal false, data.fetch("message_sent")
    assert_equal false, data.fetch("automatic_send_active")
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert AiWorkspace::DraftProvenance.valid?(
      token: data.fetch("provenance_token"), actor: @alice, room: @room,
      source_text: expected.text)
    assert_equal 1, @room.messages.count
    AiRoomContextConsent.find_by!(room: @room, user: @bob).revoke!
    assert_equal false, AiWorkspace::DraftProvenance.valid?(
      token: data.fetch("provenance_token"), actor: @alice, room: @room,
      source_text: expected.text)
  end

  test "selected source and older target remain valid through explicit paid-result review and Send" do
    sign_in @alice
    older = @room.messages.create!(user: @bob,
      body: "What are the Rails registration acceptance criteria?")
    @room.messages.create!(user: @bob,
      body: "Please send the updated landing page.")
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Use verified facts only.")
    [@alice, @bob].each do |person|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: person).grant!
    end
    args = @payload.fetch(:answer)
    full_req = AiWorkspace::GenerationOrchestrator::Request.new(
      mode: "answer", actor: @alice, room: @room, draft_text: "",
      confirmed: "1", goal_source: "room_instructions",
      expected_goal_revision: 1, request_id: args.fetch(:request_id))
    full = AiWorkspace::GenerationOrchestrator.new.prepare(request: full_req).prepared
    token = AiWorkspace::SourceSelection.issue(
      room: @room, actor: @alice, bundle: full, hint: "")
    selected_req = full_req.dup
    selected_req.source_token = token
    selected_req.selected_ids = [older.id]
    selected_req.reply_target_id = older.id
    plan = AiWorkspace::GenerationOrchestrator.new.prepare(request: selected_req)
    contract = AiWorkspace::GenerationInputContract.build!(
      plan: plan, request: selected_req)
    assert_equal "M#{older.id}", JSON.parse(contract.user_content).fetch("reply_to_ref")
    text = "Please confirm the Rails registration acceptance criteria."
    result = AiWorkspace::AnswerGeneration::Result.new(
      text: text, model: "grok-4.3", cost_ticks: 10_000_000,
      source_ids: [older.id], goal_revision: 1,
      request_id: args.fetch(:request_id), fingerprint: contract.fingerprint)
    fake = Object.new
    fake.define_singleton_method(:call) { |**_opts| result }
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:new, -> { fake }) do
        post @url, params: { answer: args.merge(source_token: token,
          selected_ids: [older.id], reply_target_id: older.id,
          prepared_review_token: answer_review_token(selected_req, contract)) }, as: :json
      end
    end
    assert_response :success
    data = response.parsed_body
    assert_equal [older.id], data.fetch("source_ids")
    assert AiWorkspace::DraftProvenance.valid?(
      token: data.fetch("provenance_token"), actor: @alice, room: @room,
      source_text: text)
    assert_difference "Message.count", 1 do
      post room_messages_path(@room), params: {
        message: { body: "", send_variant: "ai",
          ai_body: text, ai_source: text, ai_proof: data.fetch("provenance_token") }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
      assert_response :success
    end
    assert_equal true, @room.messages.order(:id).last.ai_assisted?
    assert_equal "ai_generated", @room.messages.order(:id).last.origin
    assert_equal 0, AiUsageReservation.count
  end

  test "selected source plus temporary preferences survive signed review and explicit Send" do
    sign_in @alice
    older = @room.messages.create!(user: @bob,
      body: "What are the Rails registration acceptance criteria?")
    @room.messages.create!(user: @bob,
      body: "Please send the updated landing page.")
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Use verified facts only.")
    [@alice, @bob].each do |person|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: person).grant!
    end
    args = @payload.fetch(:answer)
    full_req = AiWorkspace::GenerationOrchestrator::Request.new(
      mode: "answer", actor: @alice, room: @room, draft_text: "",
      confirmed: "1", goal_source: "room_instructions",
      expected_goal_revision: 1, request_id: args.fetch(:request_id))
    full = AiWorkspace::GenerationOrchestrator.new.prepare(request: full_req).prepared
    token = AiWorkspace::SourceSelection.issue(
      room: @room, actor: @alice, bundle: full, hint: "")
    selected_req = full_req.dup
    selected_req.source_token = token
    selected_req.selected_ids = [older.id]
    selected_req.reply_target_id = older.id
    delta = { "writing_style" => "concise", "language" => "ru", "tone" => "warm" }
    selected_req.writing_overrides = delta
    plan = AiWorkspace::GenerationOrchestrator.new.prepare(request: selected_req)
    contract = AiWorkspace::GenerationInputContract.build!(
      plan: plan, request: selected_req)
    assert_equal "M#{older.id}", JSON.parse(contract.user_content).fetch("reply_to_ref")
    assert_equal delta, contract.writing_overrides
    assert_equal delta, JSON.parse(contract.user_content).fetch("writing_preferences").slice(*delta.keys)
    text = "Please confirm the Rails registration acceptance criteria."
    result = AiWorkspace::AnswerGeneration::Result.new(
      text: text, model: "grok-4.3", cost_ticks: 10_000_000,
      source_ids: [older.id], goal_revision: 1,
      request_id: args.fetch(:request_id), fingerprint: contract.fingerprint)
    fake = Object.new
    captured = []
    fake.define_singleton_method(:call) { |**opts| captured << opts; result }
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:new, -> { fake }) do
        post @url, params: { answer: args.merge(source_token: token,
          selected_ids: [older.id], reply_target_id: older.id, writing_overrides: delta,
          prepared_review_token: answer_review_token(selected_req, contract)) }, as: :json
      end
    end
    assert_response :success
    assert_equal delta, captured.sole.fetch(:writing_overrides)
    data = response.parsed_body
    assert_equal [older.id], data.fetch("source_ids")
    assert AiWorkspace::DraftProvenance.valid?(
      token: data.fetch("provenance_token"), actor: @alice, room: @room,
      source_text: text)
    assert_not AiWorkspace::DraftProvenance.valid?(
      token: data.fetch("provenance_token") + "tampered", actor: @alice, room: @room, source_text: text)
    assert_difference "Message.count", 1 do
      post room_messages_path(@room), params: {
        message: { body: "", send_variant: "ai",
          ai_body: text, ai_source: text, ai_proof: data.fetch("provenance_token") }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
      assert_response :success
    end
    assert_equal true, @room.messages.order(:id).last.ai_assisted?
    assert_equal "ai_generated", @room.messages.order(:id).last.origin
    assert_equal 0, AiUsageReservation.count
  end

  test "explicit synthetic request never calls xAI, never reserves budget and never Sends" do
    sign_in @alice
    @room.messages.create!(user: @bob, body: "POST /orders returns 422.")
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Ask for reproducible validation evidence.")
    [@alice, @bob].each do |person|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: person).grant!
    end
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        post @url, params: reviewed_answer, as: :json
      end
    end

    assert_response :success
    data = response.parsed_body
    assert_equal true, data.fetch("synthetic")
    assert_equal false, data.fetch("provider_called")
    assert_equal false, data.fetch("budget_reserved")
    assert_equal false, data.fetch("message_sent")
    assert_equal false, data.fetch("automatic_send_active")
    assert_equal "synthetic-local-no-ai", data.fetch("model")
    assert_equal "0.000000", data.fetch("cost_usd")
    assert_includes data.fetch("text"), "СИНТЕТИЧЕСКИЙ ТЕСТ"
    assert_equal 1, @room.messages.count
    assert_equal 0, AiUsageReservation.count
    assert AiWorkspace::DraftProvenance.valid?(
      token: data.fetch("provenance_token"), actor: @alice, room: @room,
      source_text: data.fetch("text"))
  end

  test "unchanged synthetic candidate remains valid for an explicit server Send" do
    sign_in @alice
    @room.messages.create!(user: @bob, body: "POST /orders returns 422.")
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Ask for reproducible validation evidence.")
    [@alice, @bob].each do |person|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: person).grant!
    end
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        post @url, params: reviewed_answer, as: :json
      end
    end
    assert_response :success
    candidate = response.parsed_body
    assert_difference "Message.count", 1 do
      post room_messages_path(@room), params: {
        message: { body: "", send_variant: "ai",
          ai_body: candidate.fetch("text").gsub("\n", "\r\n"),
          ai_source: candidate.fetch("text").gsub("\n", "\r\n"),
          ai_proof: candidate.fetch("provenance_token") }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
      assert_response :success
    end
    assert @room.messages.order(:id).last.ai_assisted?
    assert_equal "synthetic", @room.messages.order(:id).last.origin
    assert_equal candidate.fetch("text"), @room.messages.order(:id).last.body
    assert_equal 0, AiUsageReservation.count
  end

  test "peer-only history permits synthetic Answer and explicit Send without own history grant" do
    sign_in @alice
    own = @room.messages.create!(user: @alice, body: "Withheld private author note")
    peer = @room.messages.create!(user: @bob, body: "POST orders returns a validation error.")
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Ask for reproducible validation evidence.")
    grant = AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob)
    grant.grant!
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        post @url, params: reviewed_answer, as: :json
      end
    end
    assert_response :success
    candidate = response.parsed_body
    assert_equal [peer.id], candidate.fetch("source_ids")
    assert_not_includes response.body, own.body
    assert AiWorkspace::DraftProvenance.valid?(
      token: candidate.fetch("provenance_token"), actor: @alice, room: @room,
      source_text: candidate.fetch("text"))
    assert_difference "Message.count", 1 do
      post room_messages_path(@room), params: {
        message: { body: "", send_variant: "ai", ai_body: candidate.fetch("text"),
          ai_source: candidate.fetch("text"), ai_proof: candidate.fetch("provenance_token") }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
      assert_response :success
    end
    assert_equal 0, AiUsageReservation.count
    grant.revoke!
    assert_not AiWorkspace::DraftProvenance.valid?(
      token: candidate.fetch("provenance_token"), actor: @alice, room: @room,
      source_text: candidate.fetch("text"))
  end

  %w[revoked edited deleted].each do |change|
    test "explicit Send rejects contextual candidate after source is #{change}" do
      sign_in @alice
      source = @room.messages.create!(user: @bob, body: "Original validation evidence.")
      RoomAiInstructionRevision.create!(room: @room, editor: @alice,
        revision_number: 1, content: "Use authorized evidence only.")
      grant = AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob)
      grant.grant!
      AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
        AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
          post @url, params: reviewed_answer, as: :json
        end
      end
      assert_response :success
      candidate = response.parsed_body
      assert_equal [source.id], candidate.fetch("source_ids")
      case change
      when "revoked" then grant.revoke!
      when "edited" then source.update!(body: "Changed validation evidence.")
      when "deleted" then source.destroy!
      end

      assert_no_difference ["Message.count", "AiUsageReservation.count"] do
        post room_messages_path(@room), params: { message: {
          body: "Never silently send this fallback", send_variant: "ai",
          ai_body: candidate.fetch("text"), ai_source: candidate.fetch("text"),
          ai_proof: candidate.fetch("provenance_token")
        } }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
      end
      assert_response :unprocessable_entity
      assert_match(/no message sent/i, response.body)
    end
  end

  test "explicit historical Answer requires both free review receipts and preserves Send provenance" do
    sign_in @alice
    older = @room.messages.create!(user: @bob, body: "Checkout validation is required; production is not approved.")
    18.times do |i|
      @room.messages.create!(user: @bob, body: "Weather forecast checkpoint #{i}.")
    end
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Request reproducible evidence before making commitments.")
    AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob).grant!
    selected = @payload.fetch(:answer).merge(selected_ids: [older.id], reply_target_id: older.id)
    post room_ai_generation_input_preview_path(@room), params: { preview:
      selected.except(:confirmed, :request_id).merge(mode: "answer") }, as: :json
    assert_response :success
    data = response.parsed_body
    assert_equal [older.id], data.fetch("source_ids")
    args = selected.merge(request_id: data.fetch("prepared_request_id"),
      source_token: data.fetch("source_token"), prepared_review_token: data.fetch("prepared_review_token"))
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        assert_no_difference ["AiUsageReservation.count", "Message.count"] do
          post @url, params: { answer: args.except(:source_token) }, as: :json
          assert_response :unprocessable_entity
          post @url, params: { answer: args }, as: :json
          assert_response :success
        end
      end
    end
    result = response.parsed_body
    assert_equal ["M#{older.id}"], result.dig("generation_details", "source_refs")
    assert_equal false, result.fetch("provider_called")
    assert_equal false, result.fetch("message_sent")
    proof = {token: result.fetch("provenance_token"), actor: @alice,
      room: @room, source_text: result.fetch("text")}
    assert AiWorkspace::DraftProvenance.valid?(**proof)
    older.update_columns(body: "Checkout requirements changed; production remains unapproved.")
    refute AiWorkspace::DraftProvenance.valid?(**proof)
  end

  test "free Preview and synthetic Answer bind exact knowledge and stale Send fails closed" do
    sign_in @alice
    source = @room.messages.create!(user: @bob, body: "Confirm Rails checkout validation scope.")
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Ask for confirmed evidence before agreeing.")
    AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob).grant!
    service = AiWorkspace::KnowledgeAssets.new
    asset = service.create!(room: @room, actor: @bob,
      text: "Catalogue quantities are provisional; no delivery deadline agreed.")
    asset = service.share!(room: @room, actor: @bob, id: asset.id,
      expected_revision: asset.lock_version, confirmed: true)
    path = room_ai_generation_input_preview_path(@room)
    base = @payload.fetch(:answer).except(:confirmed, :request_id).merge(mode: "answer")
    assert_no_difference ["AiUsageReservation.count", "Message.count"] do
      post path, params: {preview: base}, as: :json
      assert_response :success
      assert_not response.parsed_body.key?("knowledge_sources")
      post path, params: {preview: base.merge(knowledge_ids: [asset.id])}, as: :json
      assert_response :success
      data = response.parsed_body
      assert_equal [source.id], data.fetch("source_ids")
      assert_equal [asset.id], data.fetch("knowledge_ids")
      assert_equal [{"ref" => "K#{asset.id}", "revision" => asset.lock_version, "text" => asset.body}],
        data.fetch("knowledge_sources")
      assert_equal 2400, data.dig("effective_plan", "knowledge", "combined_max_characters")
      args = @payload.fetch(:answer).merge(knowledge_ids: [asset.id],
        request_id: data.fetch("prepared_request_id"), prepared_review_token: data.fetch("prepared_review_token"))
      AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
        AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
          post @url, params: {answer: args.except(:knowledge_ids)}, as: :json
          assert_response :unprocessable_entity
          post @url, params: {answer: args}, as: :json
          assert_response :success
        end
      end
      result = response.parsed_body
      assert_equal ["K#{asset.id}"], result.dig("generation_details", "knowledge_refs")
      assert_not_includes response.body, asset.body
      assert_equal false, result.fetch("provider_called")
      proof = {token: result.fetch("provenance_token"), actor: @alice, room: @room,
        source_text: result.fetch("text")}
      assert AiWorkspace::DraftProvenance.valid?(**proof)
      service.revoke!(room: @room, actor: @bob, id: asset.id, expected_revision: asset.lock_version)
      refute AiWorkspace::DraftProvenance.valid?(**proof)
      post room_messages_path(@room), params: {message: {
        body: "Never send fallback", send_variant: "ai", ai_body: result.fetch("text"),
        ai_source: result.fetch("text"), ai_proof: result.fetch("provenance_token")
      }}, headers: {"Accept" => "text/vnd.turbo-stream.html"}
      assert_response :unprocessable_entity
    end
  end

  test "knowledge fields are rejected in own-draft preview and malformed canonical selection" do
    sign_in @alice
    path = room_ai_generation_input_preview_path(@room)
    post path, params: {preview: {mode: "beautify", draft_text: "Review checkout.", knowledge_ids: [1]}}, as: :json
    assert_response :unprocessable_entity
    base = @payload.fetch(:answer).except(:confirmed, :request_id).merge(mode: "answer")
    [nil, [], ["1"], [1, 1], {"id" => 1}].each do |ids|
      post path, params: {preview: base.merge(knowledge_ids: ids)}, as: :json
      assert_response :unprocessable_entity
    end
  end

end
