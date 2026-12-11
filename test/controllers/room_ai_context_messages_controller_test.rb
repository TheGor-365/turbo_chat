require "test_helper"

class RoomAiContextMessagesControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @path = room_ai_context_messages_path(@room)
  end

  def grant_all
    [@alice, @bob].each do |person|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: person).grant!
    end
  end

  test "shows a paginated full-room chat inventory with individually granted sources" do
    grant_all
    first = @room.messages.create!(user: @bob, body: "Project planning milestone alpha")
    second = @room.messages.create!(user: @alice, body: "Discuss budget and dates")
    secret = @room.messages.create!(user: @bob, body: "My password is sk-proj-1234567890123456789")
    sign_in @alice

    post @path, as: :json
    assert_response :success
    payload = response.parsed_body
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal "local_review_only", payload.fetch("state")
    assert_equal false, payload.fetch("model_receives_full_history")
    assert_equal 2, payload.fetch("eligible_total")
    assert_equal 1, payload.fetch("excluded_total")
    assert_equal [second.id, first.id], payload.fetch("messages").map { |row| row.fetch("id") }
    assert_equal [[1, 1], [2, 1]],
      payload.fetch("messages").map { |row|
        [row.fetch("participant_no"), row.fetch("participant_message_no")]
      }.sort
    assert_equal [[1, 1], [2, 1]],
      payload.fetch("participants").map { |row|
        [row.fetch("participant_no"), row.fetch("eligible_count")]
      }
    assert_equal true, payload.fetch("messages").last.fetch("incoming")
    assert_not_includes response.body, secret.body

    post @path, params: {q: "MILESTONE", author_id: @bob.id.to_s}, as: :json
    assert_response :success
    assert_equal [first.id], response.parsed_body.fetch("messages").map { |row| row.fetch("id") }
    post @path, params: {author_id: 123456}, as: :json
    assert_response :unprocessable_entity
  end

  test "empty eligible inventory without grants; rejects outsiders, bad dates and public rooms" do
    @room.messages.create!(user: @bob, body: "Private text")
    sign_in @alice
    post @path, as: :json
    assert_response :success
    assert_empty response.parsed_body.fetch("messages")
    assert_equal 1, response.parsed_body.fetch("excluded_withheld_author")
    assert_not_includes response.body, "Private text"

    grant_all
    post @path, params: {from: "2026-02-30"}, as: :json
    assert_response :unprocessable_entity
    post @path, params: {page: "0"}, as: :json
    assert_response :unprocessable_entity
    sign_out @alice
    post @path, as: :json
    assert_response :unauthorized

    outsider = User.create!(email: "context-studio-outsider@example.test",
      password: "secure-password-123")
    sign_in outsider
    post @path, as: :json
    assert_response :forbidden

    sign_out outsider
    sign_in @alice
    public_room = Room.create!(name: "Public context not eligible")
    public_room.joinables.create!(user: @alice)
    post room_ai_context_messages_path(public_room), as: :json
    assert_response :forbidden
  end

  test "author and exclusions resolve across full eligible inventory without model or text disclosure" do
    grant_all
    old = @room.messages.create!(user: @bob,
      body: "Checkout scope: two staging cases only; production delivery and USD 1,200 remain unapproved.")
    own = Array.new(26) { |i| @room.messages.create!(user: @alice,
      body: "Staging checklist entry #{i + 1}: evidence pending; no production commitment.") }
    recent = @room.messages.create!(user: @bob,
      body: "Please confirm the two staging cases before agreeing to delivery.")
    sign_in @alice
    post @path, params: {q: "checklist"}, as: :json
    assert_response :success
    inventory = response.parsed_body
    fingerprint = inventory.fetch("snapshot_fingerprint")
    assert_equal 26, inventory.fetch("filtered_total")
    assert_not_includes inventory.fetch("messages").map { |row| row.fetch("id") }, old.id

    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      post @path, params: {selection: {kind: "author", author_id: @bob.id,
        snapshot_fingerprint: fingerprint}}, as: :json
      assert_response :success
      resolved = response.parsed_body
      assert_equal "local_selection_only", resolved.fetch("state")
      assert_equal [old.id, recent.id], resolved.fetch("selected_ids")
      assert_equal 2, resolved.fetch("selected_count")
      assert_equal 16, resolved.fetch("max_sources")
      assert_equal true, resolved.fetch("has_incoming")
      assert_equal false, resolved.fetch("model_receives_full_history")
      assert_equal fingerprint, resolved.fetch("snapshot_fingerprint")
      %w[messages sources source_token context_token prepared_review_token prepared_request_id].each do |key|
        assert_not resolved.key?(key)
      end
      assert_not_includes response.body, old.body

      post @path, params: {selection: {kind: "all_except", excluded_ids: own.map(&:id),
        snapshot_fingerprint: fingerprint}}, as: :json
      assert_response :success
      assert_equal [old.id, recent.id], response.parsed_body.fetch("selected_ids")

      post @path, params: {selection: {kind: "author", author_id: @alice.id,
        snapshot_fingerprint: fingerprint}}, as: :json
      assert_response :unprocessable_entity
      assert_equal "selection_exceeds_capacity", response.parsed_body.fetch("error")
      assert_equal 26, response.parsed_body.fetch("selected_count")
      assert_not response.parsed_body.key?("selected_ids")

      post @path, params: {selection: {kind: "all_except", excluded_ids: own.map(&:id) + [old.id, recent.id],
        snapshot_fingerprint: fingerprint}}, as: :json
      assert_response :unprocessable_entity
      assert_equal "selection_empty", response.parsed_body.fetch("error")

      post @path, params: {selection: {kind: "all_except", excluded_ids: [old.id],
        snapshot_fingerprint: fingerprint}}, as: :json
      assert_response :unprocessable_entity
      assert_equal "selection_exceeds_capacity", response.parsed_body.fetch("error")

      post @path, params: {selection: {kind: "all_except", excluded_ids: [old.id, recent.id] + own.drop(1).map(&:id),
        snapshot_fingerprint: fingerprint}}, as: :json
      assert_response :success
      assert_equal [own.first.id], response.parsed_body.fetch("selected_ids")
      assert_equal false, response.parsed_body.fetch("has_incoming")
    end
  end

  test "selection resolution rejects stale snapshots, unsafe exclusions and invalid request shape" do
    grant_all
    own = @room.messages.create!(user: @alice, body: "Staging verification is pending; no approved deployment date.")
    peer = @room.messages.create!(user: @bob, body: "Confirm the checkout acceptance criteria.")
    sensitive = @room.messages.create!(user: @bob, body: "My password is sk-proj-1234567890123456789")
    other = Room.create!(name: "Other inventory selection scope")
    other.joinables.create!(user: @alice)
    foreign = other.messages.create!(user: @alice, body: "Other room source")
    sign_in @alice
    post @path, as: :json
    assert_response :success
    fingerprint = response.parsed_body.fetch("snapshot_fingerprint")
    base = {kind: "all_except", snapshot_fingerprint: fingerprint}
    [[sensitive.id], [foreign.id], [own.id, own.id], [], [own.id.to_s]].each do |excluded|
      post @path, params: {selection: base.merge(excluded_ids: excluded)}, as: :json
      assert_response :unprocessable_entity
      assert_not_includes response.body, sensitive.body
      assert_not_includes response.body, foreign.body
    end
    post @path, params: {selection: base.merge(excluded_ids: [own.id]), q: "checkout"}, as: :json
    assert_response :unprocessable_entity
    post @path, params: {selection: base.merge(excluded_ids: [own.id], extra: true)}, as: :json
    assert_response :unprocessable_entity
    peer.update_columns(body: "The checkout scope changed; review again.")
    post @path, params: {selection: base.merge(excluded_ids: [own.id])}, as: :json
    assert_response :unprocessable_entity
    assert_equal "context_stale_or_consent_missing", response.parsed_body.fetch("error")

    post @path, as: :json
    assert_response :success
    current = response.parsed_body.fetch("snapshot_fingerprint")
    AiRoomContextConsent.find_by!(room: @room, user: @bob).revoke!
    post @path, params: {selection: {kind: "author", author_id: @bob.id,
      snapshot_fingerprint: current}}, as: :json
    assert_response :unprocessable_entity
    assert_equal "context_stale_or_consent_missing", response.parsed_body.fetch("error")

    sign_out @alice
    outsider = User.create!(email: "inventory-selection-outsider@example.test", password: "secure-password-123")
    sign_in outsider
    post @path, params: {selection: base.merge(excluded_ids: [own.id])}, as: :json
    assert_response :forbidden
  end

  test "revoked grant immediately removes only that author's sources" do
    grant_all
    peer = @room.messages.create!(user: @bob, body: "Revoke-sensitive source")
    own = @room.messages.create!(user: @alice, body: "Allowed own source")
    sign_in @alice
    post @path, as: :json
    assert_response :success
    AiRoomContextConsent.find_by!(room: @room, user: @bob).revoke!
    post @path, as: :json
    assert_response :success
    assert_equal [own.id], response.parsed_body.fetch("messages").map { |row| row.fetch("id") }
    assert_equal 1, response.parsed_body.fetch("excluded_withheld_author")
    assert_not_includes response.body, peer.body
  end
end
