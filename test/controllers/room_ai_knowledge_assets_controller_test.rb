# frozen_string_literal: true

require "test_helper"

class RoomAiKnowledgeAssetsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @url = room_ai_knowledge_assets_path(@room)
    @service = AiWorkspace::KnowledgeAssets.new
    @text = "Checkout scope: quantity validation only. No price or deployment deadline approved."
  end

  def asset(owner = @bob, text = @text, shared: false)
    row = @service.create!(room: @room, actor: owner, text: text)
    if shared
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: owner).grant!
      row = @service.share!(room: @room, actor: owner, id: row.id,
        expected_revision: row.lock_version, confirmed: true)
    end
    row
  end

  def item_path(row)
    room_ai_knowledge_asset_path(@room, row.id)
  end

  def test_current_owner_lifecycle_is_local_and_revision_checked
    sign_in @alice
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      assert_difference "AiKnowledgeAsset.count", 1 do
        post @url, params: {knowledge: {text: @text}}, as: :json
        assert_response :created
      end
      row = AiKnowledgeAsset.find(response.parsed_body.fetch("id"))
      assert_equal @text, response.parsed_body.fetch("text")
      assert_equal false, response.parsed_body.fetch("selectable")
      assert_equal "private, no-store", response.headers.fetch("Cache-Control")
      post share_room_ai_knowledge_asset_path(@room, row.id),
        params: {knowledge: {expected_revision: row.lock_version, confirmed: true}}, as: :json
      assert_response :unprocessable_entity
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: @alice).grant!
      post share_room_ai_knowledge_asset_path(@room, row.id),
        params: {knowledge: {expected_revision: row.lock_version, confirmed: true}}, as: :json
      assert_response :success
      assert_equal true, response.parsed_body.fetch("selectable")
      patch item_path(row), params: {knowledge: {expected_revision: row.lock_version, text: "Stale change"}}, as: :json
      assert_response :unprocessable_entity
      row.reload
      patch item_path(row), params: {knowledge: {expected_revision: row.lock_version,
        text: "Revised checkout scope; staging only."}}, as: :json
      assert_response :success
      assert_equal false, response.parsed_body.fetch("shared")
      row.reload
      post share_room_ai_knowledge_asset_path(@room, row.id),
        params: {knowledge: {expected_revision: row.lock_version, confirmed: true}}, as: :json
      assert_response :success
      row.reload
      post revoke_room_ai_knowledge_asset_path(@room, row.id),
        params: {knowledge: {expected_revision: row.lock_version}}, as: :json
      assert_response :success
      assert_equal false, response.parsed_body.fetch("share_configured")
      row.reload
      delete item_path(row), params: {knowledge: {expected_revision: row.lock_version}}, as: :json
      assert_response :no_content
      assert_not AiKnowledgeAsset.exists?(row.id)
    end
  end

  test "inventory and single item exclude unshared and revoked peer assets and forbid mutation" do
    hidden = asset(@bob, "Private catalogue note.")
    shared = asset(@bob, @text, shared: true)
    own = asset(@alice, "My private scope note.")
    sign_in @alice
    get @url, as: :json
    assert_response :success
    assert_equal [own.id, shared.id], response.parsed_body.fetch("items").map { |x| x.fetch("id") }
    assert_not_includes response.body, hidden.body
    assert_equal false, response.parsed_body.fetch("automatic_inclusion")
    get item_path(hidden), as: :json
    assert_response :forbidden
    get item_path(shared), as: :json
    assert_response :success
    assert_equal false, response.parsed_body.fetch("own")
    patch item_path(shared), params: {knowledge: {expected_revision: shared.lock_version, text: "Unauthorized edit"}}, as: :json
    assert_response :forbidden
    delete item_path(shared), params: {knowledge: {expected_revision: shared.lock_version}}, as: :json
    assert_response :forbidden
    AiRoomContextConsent.find_by!(room: @room, user: @bob).revoke!
    get @url, as: :json
    assert_response :success
    assert_equal [own.id], response.parsed_body.fetch("items").map { |x| x.fetch("id") }
    get item_path(shared), as: :json
    assert_response :forbidden
  end

  test "personal off hides peer knowledge but permits owner withdrawal and deletion" do
    peer = asset(@bob, @text, shared: true)
    own = asset(@alice, "Own reference.", shared: true)
    sign_in @alice
    revision = AiWorkspace::PersonalEnablement.read(actor: @alice).revision
    AiWorkspace::PersonalEnablement.write(actor: @alice, enabled: false, expected_revision: revision)
    get @url, as: :json
    assert_response :success
    items = response.parsed_body.fetch("items")
    assert_equal [own.id], items.map { |x| x.fetch("id") }
    assert_equal false, items.sole.fetch("selectable")
    get item_path(peer), as: :json
    assert_response :forbidden
    post revoke_room_ai_knowledge_asset_path(@room, own.id),
      params: {knowledge: {expected_revision: own.lock_version}}, as: :json
    assert_response :success
    delete item_path(own), params: {knowledge: {expected_revision: own.reload.lock_version}}, as: :json
    assert_response :no_content
  end

  test "anonymous nonmember public and cross room requests cannot disclose knowledge" do
    shared = asset(@bob, @text, shared: true)
    get @url, as: :json
    assert_response :unauthorized
    outsider = User.create!(email: "knowledge-outsider@example.test", password: "test-password-123")
    sign_in outsider
    get @url, as: :json
    assert_response :forbidden
    public_room = Room.create!(name: "Public knowledge denial", is_private: false)
    public_room.joinables.create!(user: outsider)
    get room_ai_knowledge_assets_path(public_room), as: :json
    assert_response :forbidden
    other = Room.create_private_room([outsider, @bob],
      "private_#{[outsider.id, @bob.id].sort.join('_')}")
    get room_ai_knowledge_asset_path(other, shared.id), as: :json
    assert_response :forbidden
  end

  test "cursor paging stable and departure cannot resurrect visibility" do
    sign_in @alice
    rows = 22.times.map { |i| asset(@alice, "Catalogue entry #{i}; provisional.") }
    hidden = asset(@bob, "Private peer note.")
    peer = asset(@bob, "Shared peer note.", shared: true)
    get @url, as: :json
    assert_response :success
    data = response.parsed_body
    assert_equal ([peer.id] + rows.map(&:id).reverse).first(20), data.fetch("items").map { |x| x.fetch("id") }
    get @url, params: {after_id: data.fetch("next_cursor")}, as: :json
    assert_response :success
    assert_equal rows.first(3).map(&:id).reverse, response.parsed_body.fetch("items").map { |x| x.fetch("id") }
    assert_nil response.parsed_body.fetch("next_cursor")
    # A normal browser query serializes the same cursor as a string.
    get "#{@url}?after_id=#{data.fetch('next_cursor')}", as: :json
    assert_response :success
    assert_equal rows.first(3).map(&:id).reverse, response.parsed_body.fetch("items").map { |x| x.fetch("id") }
    @room.participants.find_by!(user: @bob).destroy!
    @room.participants.create!(user: @bob)
    get item_path(peer), as: :json
    assert_response :forbidden
    get item_path(hidden), as: :json
    assert_response :forbidden
  end

  test "strict shape and unsafe text cannot mutate knowledge or spend" do
    sign_in @alice
    assert_no_difference ["AiKnowledgeAsset.count", "Message.count", "AiUsageReservation.count"] do
      [{text: ["array"]}, {text: "x" * 2401}, {text: "Contact secret@example.test."},
        {text: @text, owner_id: @bob.id}, {text: @text, shared: true}].each do |input|
        post @url, params: {knowledge: input}, as: :json
        assert_response :unprocessable_entity
      end
    end
    [["1"], {"id" => 1}, 0, -1, 1.5, true, "01", "1e2", "9" * 19].each do |cursor|
      get @url, params: {after_id: cursor}, as: :json
      assert_response :unprocessable_entity
    end
  end
end
