require "test_helper"
require "minitest/mock"

class RoomAiDraftsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
  end

  def params_for
    { draft: { text: "Safe dummy text.", preset_id: "polish_clarity",
      consent: "1", request_id: SecureRandom.uuid } }
  end

  def review_draft(payload)
    draft = payload.fetch(:draft)
    post room_ai_generation_input_preview_path(@room), params: {preview: {
      mode: "beautify", draft_text: draft.fetch(:text), preset_id: draft.fetch(:preset_id)
    }}, as: :json
    assert_response :success
    data = response.parsed_body
    {draft: draft.merge(request_id: data.fetch("prepared_request_id"),
      prepared_review_token: data.fetch("prepared_review_token"))}
  end

  # Each case gets an independent test/cache setup and respects the
  # production ingress limit of two requests per fixed 60-second window.
  {
    "absent or empty" => [nil, ""],
    "blank or oversized" => [" ", "x" * 4097],
    "object or array" => [{"token" => "forged"}, ["forged"]]
  }.each do |label, tokens|
    test "draft endpoint rejects #{label} review before creating generation service" do
      sign_in @alice
      AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
        AiWorkspace::ManualDraftGeneration.stub(:new, -> { flunk "Must not instantiate generation" }) do
          assert_no_difference ["AiUsageReservation.count", "Message.count"] do
            tokens.each do |token|
              draft = params_for.fetch(:draft)
              draft[:prepared_review_token] = token unless token.nil?
              post generate_room_ai_draft_path(@room), params: {draft: draft}, as: :json
              assert_response :unprocessable_entity
            end
          end
        end
      end
    end
  end

  test "invalid draft reviews still consume the ingress rate limit without spending" do
    sign_in @alice
    travel_to(Time.current.beginning_of_minute + 1.second) do
      AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
        AiWorkspace::ManualDraftGeneration.stub(:new, -> { flunk "Must not instantiate generation" }) do
          assert_no_difference ["AiUsageReservation.count", "Message.count"] do
            2.times do
              post generate_room_ai_draft_path(@room), params: params_for, as: :json
              assert_response :unprocessable_entity
            end
            post generate_room_ai_draft_path(@room), params: params_for, as: :json
            assert_response :too_many_requests
            assert_equal "60", response.headers["Retry-After"]
          end
        end
      end
    end
  end

  test "no secret or switch means no generated text even for an authorized member" do
    sign_in @alice
    assert_no_difference "Message.count" do
      post generate_room_ai_draft_path(@room), params: params_for
    end
    assert_response :service_unavailable
    assert_equal "no-store", response.headers["Cache-Control"].split(", ").last
    assert_not_includes response.body, "Safe dummy text."
    get room_path(@room)
    assert_select ".sd-ai-manual-generate", count: 0
  end

  test "guest and nonmember cannot generate or see another room" do
    post generate_room_ai_draft_path(@room), params: params_for
    assert_redirected_to new_user_session_path

    outsider = User.create!(email: "h3c-outsider@example.test", password: "secure-password-123")
    sign_in outsider
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      post generate_room_ai_draft_path(@room), params: params_for
      assert_response :forbidden
      assert_not_includes response.body, "Safe dummy text."
    end
  end

  test "translate cannot bypass the explicit language selection" do
    sign_in @alice
    original = Message.count
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      post generate_room_ai_draft_path(@room), params: {
        draft: params_for.fetch(:draft).merge(preset_id: "translate_preserving_tone", prepared_review_token: "invalid-review")
      }
    end
    assert_response :unprocessable_entity
    assert_equal original, Message.count
    assert_not_includes response.body, "Safe dummy text."
  end

  test "paid unchanged result has measured cost but no AI revision proof" do
    sign_in @alice
    original = params_for
    result = AiWorkspace::ManualDraftGeneration::Result.new(
      text: original.fetch(:draft).fetch(:text), model: "grok-4.3", cost_ticks: 6_890_000)
    fake = Object.new
    calls = []
    fake.define_singleton_method(:call) { |**args| calls << args; result }
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:new, -> { fake }) do
        assert_no_difference "Message.count" do
          post generate_room_ai_draft_path(@room), params: review_draft(original)
        end
        assert_response :success
        assert_equal "unchanged", response.parsed_body.fetch("outcome")
        assert_equal result.text, response.parsed_body.fetch("text")
        assert_equal "0.000689", response.parsed_body.fetch("cost_usd")
        assert_nil response.parsed_body.fetch("provenance_token")
      end
    end
    assert_equal ["Safe dummy text."], calls.map { |args| args.fetch(:draft_text) }
  end

  test "changed result retains signed provenance without sending" do
    sign_in @alice
    result = AiWorkspace::ManualDraftGeneration::Result.new(
      text: "An improved synthetic draft.", model: "grok-4.3", cost_ticks: 500_000)
    fake = Object.new
    calls = []
    fake.define_singleton_method(:call) { |**args| calls << args; result }
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:new, -> { fake }) do
        assert_no_difference "Message.count" do
          post generate_room_ai_draft_path(@room), params: review_draft(params_for)
        end
        assert_response :success
        assert_equal "changed", response.parsed_body.fetch("outcome")
        assert_equal result.text, response.parsed_body.fetch("text")
        assert_operator response.parsed_body.fetch("provenance_token").length, :>, 20
      end
    end
    assert_equal ["Safe dummy text."], calls.map { |args| args.fetch(:draft_text) }
  end

  test "prepared own draft review binds exact preview to request and rejects changed input before reservation" do
    sign_in @alice
    text = "Eric, investigate quantity filtering before implementation. The proposed USD 1,200 budget and Friday report remain unapproved."
    preview = { mode: "beautify", working_copy: true, draft_text: text,
      preset_id: "concise", writing_language: "en", writing_tone: "professional" }
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      assert_no_difference ["AiUsageReservation.count", "Message.count"] do
        post room_ai_generation_input_preview_path(@room), params: { preview: preview }, as: :json
        assert_response :success
        review = response.parsed_body
        token = review.fetch("prepared_review_token")
        request_id = review.fetch("prepared_request_id")
        prepared = AiWorkspace::OwnDraftPreflight.new.prepare(actor: @alice, room: @room,
          draft_text: text, preset_id: "concise", writing_language: "en",
          writing_tone: "professional", approved_preview: true)
        revision = AiWorkspace::PersonalEnablement.authorize!(actor: @alice).revision
        assert AiWorkspace::PreparedSpendReview.verify_own_draft!(token: token,
          actor: @alice, room: @room, prepared: prepared, request_id: request_id,
          personal_revision: revision)
        draft = { text: text + " Start implementation now.", preset_id: "concise",
          writing_language: "en", writing_tone: "professional", consent: "1",
          request_id: request_id, prepared_review_token: token }
        post generate_room_ai_draft_path(@room), params: { draft: draft }, as: :json
        assert_response :unprocessable_entity
        post generate_room_ai_draft_path(@room), params: {
          draft: draft.merge(text: text, request_id: SecureRandom.uuid)
        }, as: :json
        assert_response :unprocessable_entity
      end
    end
  end

  test "prepared translation review rejects target drift tampering expiry and personal revision drift" do
    sign_in @alice
    text = "Eric, verify that missing, zero and negative quantities never create orders. Production root cause is unconfirmed."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      assert_no_difference ["AiUsageReservation.count", "Message.count"] do
        post room_ai_generation_input_preview_path(@room), params: { preview: {
          mode: "beautify", working_copy: true, draft_text: text,
          preset_id: "translate_preserving_tone", target_locale: "es"
        } }, as: :json
        assert_response :success
        review = response.parsed_body
        token = review.fetch("prepared_review_token")
        request_id = review.fetch("prepared_request_id")
        revision = AiWorkspace::PersonalEnablement.authorize!(actor: @alice).revision
        prep = AiWorkspace::OwnDraftPreflight.new
        spanish = prep.prepare(actor: @alice, room: @room, draft_text: text,
          preset_id: "translate_preserving_tone", target_locale: "es", approved_preview: true)
        russian = prep.prepare(actor: @alice, room: @room, draft_text: text,
          preset_id: "translate_preserving_tone", target_locale: "ru", approved_preview: true)
        args = { token: token, actor: @alice, room: @room, prepared: spanish,
          request_id: request_id, personal_revision: revision }
        assert AiWorkspace::PreparedSpendReview.verify_own_draft!(**args)
        [ { prepared: russian }, { token: token + "x" }, { actor: @bob } ].each do |delta|
          assert_raises(AiWorkspace::Errors::InvalidSelection) do
            AiWorkspace::PreparedSpendReview.verify_own_draft!(**args.merge(delta))
          end
        end
        travel 11.minutes do
          assert_raises(AiWorkspace::Errors::InvalidSelection) do
            AiWorkspace::PreparedSpendReview.verify_own_draft!(**args)
          end
        end
        updated = AiWorkspace::PersonalEnablement.write(actor: @alice, enabled: false,
          expected_revision: revision)
        restored = AiWorkspace::PersonalEnablement.write(actor: @alice, enabled: true,
          expected_revision: updated.revision)
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          AiWorkspace::PreparedSpendReview.verify_own_draft!(**args.merge(personal_revision: restored.revision))
        end
      end
    end
  end

  test "contextual review binds exact transport and source versions before reserving and blocks replay" do
    sign_in @alice
    source = @room.messages.create!(user: @bob,
      body: "Quantity 2 disappears during controller parameter filtering. Production root cause remains unconfirmed.")
    [@alice, @bob].each do |person|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: person).grant!
    end
    text = "Eric, investigate quantity filtering before implementation. The proposed USD 1,200 budget remains unapproved."
    preview = { mode: "beautify", contextual: true, draft_text: text,
      preset_id: "concise", writing_language: "en", writing_tone: "professional" }
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
        assert_no_difference ["AiUsageReservation.count", "Message.count"] do
          post room_ai_generation_input_preview_path(@room), params: { preview: preview }, as: :json
          assert_response :success
        end
        data = response.parsed_body
        assert_equal [source.id], data.fetch("source_ids")
        token = data.fetch("prepared_review_token")
        prepared = AiWorkspace::OwnDraftPreflight.new.prepare(actor: @alice, room: @room,
          draft_text: text, preset_id: "concise", writing_language: "en",
          writing_tone: "professional", approved_preview: true)
        preflight = AiWorkspace::ContextualDraftPreflight.new
        snapshot = preflight.verify_token!(token: data.fetch("context_token"),
          actor: @alice, room: @room, prepared: prepared)
        args = { actor: @alice, room: @room, prepared: prepared, snapshot: snapshot,
          token: token, request_id: data.fetch("prepared_request_id"),
          personal_revision: snapshot.personal_revision }
        assert AiWorkspace::PreparedSpendReview.verify_contextual_draft!(**args)
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          AiWorkspace::PreparedSpendReview.verify_own_draft!(**args.except(:snapshot))
        end
        # Same visible text but a different source version is still stale.
        source.update_columns(updated_at: source.updated_at + 1.second)
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          AiWorkspace::PreparedSpendReview.verify_contextual_draft!(**args)
        end
        assert_equal 0, AiUsageReservation.count

        post room_ai_generation_input_preview_path(@room), params: { preview: preview }, as: :json
        assert_response :success
        fresh = response.parsed_body
        snapshot = preflight.verify_token!(token: fresh.fetch("context_token"),
          actor: @alice, room: @room, prepared: prepared)
        expected_body = AiWorkspace::Providers::XaiResponses.compile_contextual_draft(prepared,
          bundle: snapshot.bundle, room_id: @room.id, actor_id: @alice.id).fetch(:body)
        bodies = []
        output = JSON.generate(status: "completed", model: "grok-4.3",
          output: [{ type: "message", role: "assistant", content: [{
            type: "output_text", text: "Eric, investigate quantity filtering before implementation. The proposed USD 1,200 budget is not approved."
          }] }], usage: { input_tokens: 240, output_tokens: 40, cost_in_usd_ticks: 6_000_000 })
        provider = AiWorkspace::Providers::XaiResponses.new(api_key: "xai-fixture-not-a-real-key",
          transport: ->(request) {
            bodies << request.body
            Struct.new(:code, :body).new("200", output)
          })
        generation = AiWorkspace::ManualDraftGeneration.new(provider_factory: ->(_key) { provider })
        request_id = fresh.fetch("prepared_request_id")
        draft = { text: text, preset_id: "concise", writing_language: "en",
          writing_tone: "professional", consent: "1", request_id: request_id,
          context_token: fresh.fetch("context_token"), prepared_review_token: fresh.fetch("prepared_review_token") }
        previous_key = ENV["XAI_API_KEY"]
        begin
          ENV["XAI_API_KEY"] = "xai-fixture-not-a-real-key"
          AiWorkspace::ManualDraftGeneration.stub(:new, -> { generation }) do
            assert_no_difference ["AiUsageReservation.count", "Message.count"] do
              post generate_room_ai_draft_path(@room), params: { draft: draft.merge(prepared_review_token: token) }, as: :json
              assert_response :unprocessable_entity
            end
            assert_empty bodies
            assert_no_difference "Message.count" do
              assert_difference "AiUsageReservation.count", 1 do
                post generate_room_ai_draft_path(@room), params: { draft: draft }, as: :json
                assert_response :success
              end
            end
            assert_equal [expected_body], bodies
            row = AiUsageReservation.find_by!(user: @alice, room: @room, purpose: "beautify")
            assert_equal "settled", row.state
            assert_equal 6_000_000, row.actual_ticks
            assert_equal [source.id], response.parsed_body.fetch("source_ids")
            assert_no_difference ["AiUsageReservation.count", "Message.count"] do
              assert_raises(AiWorkspace::Errors::BudgetExceeded) do
                generation.call(actor: @alice, room: @room, draft_text: text,
                  preset_id: "concise", writing_language: "en", writing_tone: "professional",
                  request_id: request_id, confirmed: "1", context_snapshot: snapshot,
                  prepared_review_token: fresh.fetch("prepared_review_token"))
              end
            end
            assert_equal [expected_body], bodies
          end
        ensure
          ENV["XAI_API_KEY"] = previous_key
        end
      end
    end
  end

  test "manual enabled state reveals only opt-in UI and never silently posts a message" do
    sign_in @alice
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      get room_path(@room)
      assert_response :success
      assert_select ".sd-ai-manual-generate input[type=checkbox]", count: 0
      assert_select ".sd-ai-manual-generate button[data-action='click->ai-draft#generate'][disabled]", count: 1
      assert_select ".sd-ai-manual-generate .sd-ai-consent-note", count: 0
      assert_select ".sd-ai-policy-card--cost li",
        text: I18n.t("ui.chat_compose.policy_cost_reservation", locale: :en)
      assert_select "form.message-composer", count: 1
    end
  end
end
