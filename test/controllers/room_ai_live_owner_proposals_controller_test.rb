# frozen_string_literal: true

require "test_helper"

class RoomAiLiveOwnerProposalsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  def setup
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer],
      "private_#{[@owner.id, @peer.id].sort.join('_')}")
    @url = room_ai_live_owner_proposals_path(@room)
  end

  test "anonymous and nonmembers cannot read owner proposals" do
    get @url, as: :json
    assert_response :unauthorized

    outsider = User.create!(email: "live-proposal-outsider@example.test", password: "test-password-123")
    sign_in outsider
    get @url, as: :json
    assert_response :forbidden
    assert_equal "private, no-store", response.headers.fetch("Cache-Control")
  end

  test "the customer cannot read the owner's private proposal inbox" do
    sign_in @peer
    get @url, as: :json
    assert_response :forbidden
    assert_no_match(/candidate_body|faq_hmac|response_hmac/, response.body)
  end

  test "the production owner inbox stays closed in nonproduction" do
    sign_in @owner
    assert_no_difference "AiDialogueLiveOwnerProposal.count" do
      get @url, as: :json
      assert_response :forbidden
    end
  end

  test "proposal review is explicitly unavailable outside production" do
    sign_in @owner
    assert_no_difference "AiDialogueLiveOwnerProposal.count" do
      patch review_room_ai_live_owner_proposal_path(@room, 1),
        params: {proposal: {confirmed: true, decision: "accept", expected_status: "pending"}}, as: :json
      assert_response :forbidden
    end
  end

  test "proposal review rejects unrecognized decisions before reaching the service" do
    sign_in @owner
    patch review_room_ai_live_owner_proposal_path(@room, 1),
      params: {proposal: {confirmed: true, decision: "send", expected_status: "pending"}}, as: :json
    assert_response :unprocessable_entity
  end
end
