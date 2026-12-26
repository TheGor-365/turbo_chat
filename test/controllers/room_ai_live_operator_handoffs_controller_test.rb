# frozen_string_literal: true

require "test_helper"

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

  test "outsiders cannot inspect another owner's handoff queue" do
    outsider = User.create!(email: "live-handoff-outsider@example.test", password: "test-password-123")
    sign_in outsider
    get @url, as: :json
    assert_response :forbidden
  end
end
