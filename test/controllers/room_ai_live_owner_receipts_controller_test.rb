# frozen_string_literal: true

require "test_helper"
require "minitest/mock"

class RoomAiLiveOwnerReceiptsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  def setup
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer],
      "private_#{[@owner.id, @peer.id].sort.join('_')}")
    @url = room_ai_live_owner_receipts_path(@room)
  end

  test "anonymous and non-owner requests cannot read or acknowledge live receipts" do
    get @url, as: :json
    assert_response :unauthorized

    sign_in @peer
    get @url, as: :json
    assert_response :forbidden
    assert_equal "private, no-store", response.headers.fetch("Cache-Control")

    patch acknowledge_room_ai_live_owner_receipt_path(@room, 1),
      params: {receipt: {confirmed: true, expected_status: "pending"}}, as: :json
    assert_response :forbidden
  end

  test "live receipt routes remain closed outside production" do
    sign_in @owner
    get @url, as: :json
    assert_response :forbidden
    assert_equal "private, no-store", response.headers.fetch("Cache-Control")
    patch acknowledge_room_ai_live_owner_receipt_path(@room, 1),
      params: {receipt: {confirmed: true, expected_status: "pending"}}, as: :json
    assert_response :forbidden
  end

  test "cursor and page size are strictly bounded before inbox access" do
    sign_in @owner
    ["-1", "01", "1.2", "999999999999999999999"].each do |cursor|
      get @url, params: {after_event_id: cursor}, as: :json
      assert_response :unprocessable_content
    end
    ["0", "21", "01", "100"].each do |limit|
      get @url, params: {limit: limit}, as: :json
      assert_response :unprocessable_content
    end
  end

  test "acknowledgement accepts only explicit pending receipt confirmation" do
    sign_in @owner
    [
      {receipt: {confirmed: true, expected_status: "acknowledged"}},
      {receipt: {confirmed: true, expected_status: "pending", send: true}},
      {receipt: {confirmed: false, expected_status: "pending"}}
    ].each do |payload|
      patch acknowledge_room_ai_live_owner_receipt_path(@room, 1), params: payload, as: :json
      assert_response :unprocessable_content
    end
  end

  test "owner room surface mounts receipt projection only for the exact live scope" do
    scope = AiWorkspace::DialoguePilotScope::Scope.new(room_id: @room.id,
      owner_id: @owner.id, customer_id: @peer.id, fingerprint: "a" * 64)
    sign_in @owner
    AiWorkspace::DialoguePilotScope.stub(:current, scope) do
      %w[en ru hy es].each do |locale|
        get room_path(@room, ui_locale: locale)
        assert_response :success, response.body.first(2_000)
        assert_select "#sd-dialogue-live-receipts", count: 1
        copy = I18n.t("ui.dialogue_automation.live_receipts", locale: locale, raise: true)
        assert_equal %i[acknowledge_short changed delivery_not_attempted empty error loading
          message_deleted message_present more retry_short saving seen states title uncertain].sort,
          copy.keys.map(&:to_sym).sort
      end
      sign_out @owner
      sign_in @peer
      get room_path(@room)
      assert_response :success, response.body.first(2_000)
      assert_select "#sd-dialogue-live-receipts", count: 0
    end
  end
end
