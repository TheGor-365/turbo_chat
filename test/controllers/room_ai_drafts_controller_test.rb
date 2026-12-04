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
        draft: params_for.fetch(:draft).merge(preset_id: "translate_preserving_tone")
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
          post generate_room_ai_draft_path(@room), params: original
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
          post generate_room_ai_draft_path(@room), params: params_for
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
