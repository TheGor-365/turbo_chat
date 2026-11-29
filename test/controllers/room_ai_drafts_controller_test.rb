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
