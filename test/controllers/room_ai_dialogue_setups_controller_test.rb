# frozen_string_literal: true

require "test_helper"

class RoomAiDialogueSetupsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  def setup
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer], "private_#{[@owner.id, @peer.id].sort.join('_')}")
    [@owner, @peer].each { |user| AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant! }
    AiConversationGoal.create!(room: @room, user: @owner, revision: 1, active: true,
      purpose: "Collect staging order validation evidence before estimating; no price or deadline approved.")
    @url = room_ai_dialogue_setup_path(@room)
    @review_url = review_room_ai_dialogue_setup_path(@room)
    @peer_url = peer_room_ai_dialogue_setup_path(@room)
  end

  def selection
    {expected_revision: 0, preset: "clarify_and_handoff_v1", locale: "ru",
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      schedule: {timezone: "Etc/UTC", windows: (1..7).map { |day| [day, 0, 1440] }},
      use_instruction: false}
  end

  test "authenticated owner reviews applies reloads and stops an exact preset without runtime effects" do
    get @url, as: :json
    assert_response :unauthorized
    sign_in @owner
    get @url, as: :json
    assert_response :success
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal "not_configured", response.parsed_body.dig("setup", "status")
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count",
      "AiUsageReservation.count", "AiDialogueSimulation.count", "Message.count", "Notification.count"] do
      post @review_url, params: {automation: selection}, as: :json
      assert_response :success
      assert_equal "review", response.parsed_body.fetch("status")
      refute response.parsed_body.key?("knowledge_receipt")
    end
    token = response.parsed_body.fetch("review_token")
    assert_no_difference ["AiDialogueConsentEvent.count", "AiUsageReservation.count", "Message.count", "Notification.count"] do
      assert_difference "AiDialoguePolicyRevision.count", 1 do
        patch @url, params: {automation: selection.merge(confirmed: true, review_token: token)}, as: :json
        assert_response :success
        assert_equal 1, response.parsed_body.fetch("applied_revision")
        assert_equal "clarify_and_handoff_v1", response.parsed_body.dig("setup", "preset")
      end
      get @url, as: :json
      assert_response :success
      assert_equal "ru", response.parsed_body.dig("setup", "locale")
      assert_equal "automation_consent_required", response.parsed_body.dig("readiness", "blocker")
      assert_equal false, response.parsed_body.dig("setup", "activation_available")
      patch @url, params: {automation: selection.merge(confirmed: true, review_token: token)}, as: :json
      assert_response :conflict
      patch @url, params: {automation: {mode: "off", expected_revision: 1, confirmed: true}}, as: :json
      assert_response :success
      assert_equal "off", response.parsed_body.dig("setup", "status")
    end
  end

  test "actual peer reviews safe terms grants and withdraws without owner private data or runtime authority" do
    sign_in @owner
    post @review_url, params: {automation: selection}, as: :json
    assert_response :success
    token = response.parsed_body.fetch("review_token")
    patch @url, params: {automation: selection.merge(confirmed: true, review_token: token)}, as: :json
    assert_response :success
    sign_out @owner
    sign_in @peer
    get @url, as: :json
    assert_equal "not_configured", response.parsed_body.dig("setup", "status")
    get @peer_url, as: :json
    assert_response :success
    terms = response.parsed_body
    assert_equal "configured", terms.fetch("status")
    assert_equal true, terms.fetch("grant_available")
    %w[goal goal_revision script review_token knowledge_receipt owner_id].each { |key| refute terms.key?(key) }
    decision = {expected_revision: terms.fetch("revision"), expected_event_id: nil, granted: true, confirmed: true}
    assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count", "AiDialogueSimulation.count"] do
      assert_difference "AiDialogueConsentEvent.count", 1 do
        patch @peer_url, params: {consent: decision}, as: :json
        assert_response :success
        assert_equal "granted", response.parsed_body.fetch("peer_decision")
        assert_equal false, response.parsed_body.fetch("send_authorized")
      end
      event = response.parsed_body.fetch("expected_event_id")
      AiRoomContextConsent.find_by!(room: @room, user: @owner).revoke!
      get @peer_url, as: :json
      assert_response :success
      assert_equal "review_required", response.parsed_body.fetch("status")
      assert_equal true, response.parsed_body.fetch("withdraw_available")
      patch @peer_url, params: {consent: decision.merge(expected_event_id: event, granted: false)}, as: :json
      assert_response :success
      assert_equal "revoked", response.parsed_body.fetch("peer_decision")
    end
  end

  test "product review returns a specific capacity blocker without dropping approved sources" do
    assets = AiWorkspace::KnowledgeAssets.new
    ["a" * 2400, "Staging validation still requires a redacted reproduction payload."].each do |body|
      asset = assets.create!(room: @room, actor: @peer, text: body)
      assets.share!(room: @room, actor: @peer, id: asset.id,
        expected_revision: asset.lock_version, confirmed: true)
    end
    sign_in @owner
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count", "AiUsageReservation.count", "Message.count"] do
      post @review_url, params: {automation: selection}, as: :json
      assert_response :unprocessable_entity
      assert_equal "source_capacity_exceeded", response.parsed_body.fetch("error")
    end
  end

  test "product API rejects forged sources and owner IDs stale proof wrong media and nonmembers" do
    sign_in @owner
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count", "AiUsageReservation.count"] do
      post @review_url, params: {automation: selection.merge(knowledge_ids: [1])}, as: :json
      assert_response :unprocessable_entity
      post @review_url, params: {automation: selection}
      assert_response :unsupported_media_type
      post @review_url, params: {automation: selection}, as: :json
      assert_response :success
      token = response.parsed_body.fetch("review_token")
      patch @url, params: {automation: selection.merge(max_turns: 3, confirmed: true, review_token: token)}, as: :json
      assert_response :conflict
      patch @peer_url, params: {consent: {owner_id: @peer.id, expected_revision: 1,
        expected_event_id: nil, granted: true, confirmed: true}}, as: :json
      assert_response :unprocessable_entity
      get room_ai_dialogue_setup_path(rooms(:one)), as: :json
      assert_response :forbidden
      @room.participants.find_by!(user: @owner).destroy!
      get @url, as: :json
      assert_response :forbidden
    end
  end
end
