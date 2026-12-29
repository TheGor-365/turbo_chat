require "test_helper"

class RoomInboxChannelTest < ActionCable::Channel::TestCase
  tests RoomInboxChannel

  test "subscribes only to authenticated account's own inbox stream" do
    alice, bob = users(:one), users(:two)
    stub_connection current_user: alice
    subscribe user_id: bob.id, room_id: rooms(:two).id

    assert subscription.confirmed?
    assert_has_stream RoomInboxChannel.stream_name(alice.id)
  end

  test "anonymous inbox subscriptions are rejected" do
    stub_connection current_user: nil
    subscribe user_id: users(:one).id
    assert subscription.rejected?
  end

  test "notifications contain no message bodies or peer identity" do
    alice, bob = users(:one), users(:two)
    stream = RoomInboxChannel.stream_name(alice.id)
    other = RoomInboxChannel.stream_name(bob.id)

    assert_broadcasts(stream, 1) do
      assert_broadcasts(other, 0) do
        RoomInboxChannel.notify(alice)
      end
    end

    event = JSON.parse(broadcasts(stream).last)
    assert_equal({ "type" => "changed" }, event)
  end
  test "knowledge invalidations contain only a signal and never notify unrelated or private draft peers" do
    alice, bob = users(:one), users(:two)
    outsider = User.create!(email: "knowledge-signal-outsider@example.test", password: "test-password-123")
    room = Room.create_private_room([alice, bob], "private_#{[alice.id, bob.id].sort.join('_')}")
    AiRoomContextConsent.find_or_initialize_by(room: room, user: alice).grant!
    own, peer, unrelated = [alice, bob, outsider].map { |user| RoomInboxChannel.stream_name(user.id) }
    service = AiWorkspace::KnowledgeAssets.new
    asset = nil
    assert_broadcasts(unrelated, 0) do
      assert_broadcasts(peer, 0) do
        assert_broadcast_on(own, {type: "ai_context_changed"}) do
          asset = service.create!(room: room, actor: alice,
            text: "Private scope; price and date not agreed.")
        end
      end
      assert_broadcast_on(peer, {type: "ai_context_changed"}) do
        asset = service.share!(room: room, actor: alice, id: asset.id,
          expected_revision: asset.lock_version, confirmed: true)
      end
      assert_broadcast_on(peer, {type: "ai_context_changed"}) do
        asset = service.edit!(room: room, actor: alice, id: asset.id,
          expected_revision: asset.lock_version, text: "Revised scope; approval pending.")
      end
      assert_broadcasts(peer, 0) do
        service.delete!(room: room, actor: alice, id: asset.id, expected_revision: asset.lock_version)
      end
      assert_broadcast_on(peer, {type: "ai_context_changed"}) do
        AiRoomContextConsent.find_by!(room: room, user: alice).revoke!
      end
      assert_broadcast_on(own, {type: "ai_context_changed"}) do
        assert_broadcast_on(peer, {type: "ai_context_changed"}) do
          room.participants.find_by!(user: bob).destroy!
        end
      end
    end
    assert broadcasts(peer).all? { |event| JSON.parse(event).keys == ["type"] }
  end

  test "AI context and membership invalidations exclude cohort-quarantined legacy members" do
    owner, customer = users(:one), users(:two)
    outsider = User.create!(email: "inbox-cohort-outsider@example.test",
      password: "secure-password-123")
    legacy = Room.create!(name: "inbox-cohort-legacy", kind: "private_group",
      is_private: true, owner: outsider)
    legacy.participants.create!(user: outsider, group_role: "owner")
    legacy.participants.create!(user: customer, group_role: "member")
    exact = Room.create_private_room([owner, customer],
      "private_#{[owner.id, customer.id].sort.join('_')}")
    previous = ENV[PilotCohortAccess::ENV_KEY]
    ENV[PilotCohortAccess::ENV_KEY] = "#{exact.id}:#{owner.id}:#{customer.id}"
    begin
      [owner, customer, outsider].each do |user|
        assert_no_broadcasts RoomInboxChannel.stream_name(user.id) do
          RoomInboxChannel.notify_ai_context(room_id: legacy.id,
            owner_id: outsider.id, shared: true)
          RoomInboxChannel.notify_membership(legacy)
        end
      end
    ensure
      ENV[PilotCohortAccess::ENV_KEY] = previous
    end
  end

  test "rolled back knowledge mutation does not emit a committed invalidation" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob], "private_#{[alice.id, bob.id].sort.join('_')}")
    assert_no_broadcasts RoomInboxChannel.stream_name(alice.id) do
      AiKnowledgeAsset.transaction(requires_new: true) do
        AiWorkspace::KnowledgeAssets.new.create!(room: room, actor: alice,
          text: "Uncommitted staging scope.")
        raise ActiveRecord::Rollback
      end
    end
    assert_not AiKnowledgeAsset.where(room: room).exists?
  end

end
