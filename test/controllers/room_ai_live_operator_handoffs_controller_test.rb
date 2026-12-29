# frozen_string_literal: true

require "test_helper"
require "minitest/mock"

class RoomAiLiveOperatorHandoffsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  def setup
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer],
      "private_#{[@owner.id, @peer.id].sort.join('_')}")
    @url = room_ai_live_operator_handoffs_path(@room)
  end

  test "anonymous and customer access to operator handoffs is denied" do
    get @url, as: :json
    assert_response :unauthorized

    sign_in @peer
    get @url, as: :json
    assert_response :forbidden
    assert_equal "private, no-store", response.headers.fetch("Cache-Control")
  end

  test "operator handoff routes remain closed outside production" do
    sign_in @owner
    assert_no_difference "AiDialogueLiveOperatorHandoff.count" do
      get @url, as: :json
      assert_response :forbidden
      patch acknowledge_room_ai_live_operator_handoff_path(@room, 1),
        params: {handoff: {confirmed: true, expected_status: "pending"}}, as: :json
      assert_response :forbidden
    end
  end

  test "acknowledgement requires exact explicit confirmation contract" do
    sign_in @owner
    patch acknowledge_room_ai_live_operator_handoff_path(@room, 1),
      params: {handoff: {confirmed: true, expected_status: "acknowledged"}}, as: :json
    assert_response :unprocessable_content
  end

  test "acknowledgement cannot carry an alternate action or Send request" do
    sign_in @owner
    assert_no_difference "Message.count" do
      patch acknowledge_room_ai_live_operator_handoff_path(@room, 1),
        params: {handoff: {confirmed: true, expected_status: "pending", send: true}}, as: :json
      assert_response :unprocessable_content
    end
  end

  test "close is a separate exact confirmed action and is disabled outside production" do
    sign_in @owner
    url = close_room_ai_live_operator_handoff_path(@room, 1)
    assert_no_difference ["Message.count", "AiUsageReservation.count", "AiDialogueSimulationEvent.count"] do
      patch url, params: {handoff: {confirmed: false, expected_status: "pending"}}, as: :json
      assert_response :unprocessable_content
      patch url, params: {handoff: {confirmed: true, expected_status: "stale"}}, as: :json
      assert_response :unprocessable_content
      patch url, params: {handoff: {confirmed: true, expected_status: "pending", send: true}}, as: :json
      assert_response :unprocessable_content
      patch url, params: {handoff: {confirmed: true, expected_status: "acknowledged"}}, as: :json
      assert_response :forbidden
    end
  end

  test "outsiders cannot inspect another owner's handoff queue" do
    outsider = User.create!(email: "live-handoff-outsider@example.test", password: "test-password-123")
    sign_in outsider
    get @url, as: :json
    assert_response :forbidden
  end
  test "normal nonproduction room never mounts live owner handoffs" do
    sign_in @owner
    get room_path(@room)
    assert_response :success, response.body.first(2_000)
    assert_select "#sd-dialogue-live-handoffs", count: 0
  end

  test "only exact room owner gets the shell and all reason translations exist" do
    # Stub only scope discovery for presentation; do not change the actual
    # production-only inbox/acknowledgement authorization or runtime.
    scope = AiWorkspace::DialoguePilotScope::Scope.new(room_id: @room.id,
      owner_id: @owner.id, customer_id: @peer.id, fingerprint: "a" * 64)
    sign_in @owner
    AiWorkspace::DialoguePilotScope.stub(:current, scope) do
      %w[en ru hy es].each do |locale|
        get room_path(@room, ui_locale: locale)
        assert_response :success, response.body.first(2_000)
        assert_select "#sd-dialogue-live-handoffs", count: 1
        assert_select "#sd-dialogue-live-handoffs ul", count: 1 do
          assert_select "li", count: 0
        end
        copy = I18n.t("ui.dialogue_automation.live_handoffs", locale: locale, raise: true)
        assert_equal AiDialogueLiveOperatorHandoff::REASONS.uniq.sort,
          copy.fetch(:reasons).keys.map(&:to_s).sort
        assert_equal %w[acknowledged closed pending stale], copy.fetch(:states).keys.map(&:to_s).sort
        %i[close close_short close_title confirm_close closing closed close_uncertain closed_at seen_before_close].each do |key|
          assert copy.fetch(key).present?, "missing #{locale} #{key}"
        end
      end
      sign_out @owner
      sign_in @peer
      get room_path(@room)
      assert_response :success, response.body.first(2_000)
      assert_select "#sd-dialogue-live-handoffs", count: 0
    end
    sign_out @peer
    sign_in @owner
    unrelated_scope = scope.dup
    unrelated_scope.room_id = @room.id + 1
    AiWorkspace::DialoguePilotScope.stub(:current, unrelated_scope) do
      get room_path(@room)
      assert_response :success, response.body.first(2_000)
      assert_select "#sd-dialogue-live-handoffs", count: 0
    end
  end
end
