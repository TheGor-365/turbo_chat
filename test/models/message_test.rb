require "test_helper"

class MessageTest < ActiveSupport::TestCase
  include ActionCable::TestHelper

  test "message broadcast append targets only the originating room canvas" do
    room = rooms(:one)
    alice = users(:one)
    stream = Turbo::StreamsChannel.send(:stream_name_from, [room, alice])
    broadcasts = capture_broadcasts(stream) do
      room.messages.create!(user: alice, body: "Landing page staging scope remains unchanged.")
    end
    assert_equal 1, broadcasts.length
    payload = Nokogiri::HTML.fragment(broadcasts.first)
    tag = payload.at_css("turbo-stream[action=append]")
    assert tag, "Expected an actual append broadcast"
    assert_equal room.message_stream_target, tag["targets"]
    assert_nil tag["target"]
    assert_includes broadcasts.first, "Landing page staging scope remains unchanged."
  end
  test "committing a message never autosaves an unsent sibling from the cached room" do
    room = rooms(:one)
    alice = users(:one)
    pending = room.messages.build(user: alice,
      body: "Draft only: the landing page estimate is not approved.")
    committed = nil
    assert_difference "Message.count", 1 do
      committed = room.messages.create!(user: alice,
        body: "Please confirm the staging reproduction before discussing the estimate.")
    end
    assert committed.persisted?
    assert pending.new_record?
    refute Message.exists?(room_id: room.id, body: pending.body)
    assert room.reload.last_message_at
  end

  test "reaction belongs to a message and is unique per user and emoji" do
    msg = rooms(:one).messages.create!(user: users(:one), body: "React here")
    first = msg.message_reactions.create!(user: users(:one), emoji: "👍")
    assert first.persisted?
    assert_raises(ActiveRecord::RecordNotUnique) do
      MessageReaction.create!(message: msg, user: users(:one), emoji: "👍")
    end

    invalid = msg.message_reactions.build(user: users(:one), emoji: "<script>")
    assert_not invalid.valid?

    missing_room_member = msg.message_reactions.build(user: users(:two), emoji: "❤️")
    assert_not missing_room_member.valid?
    assert_match(/not accessible/, missing_room_member.errors.full_messages.to_sentence)
  end

  test "reply target must belong to the same room" do
    parent = rooms(:one).messages.create!(user: users(:one), body: "Original")
    good = rooms(:one).messages.build(user: users(:one), body: "In thread", reply_to: parent)
    assert good.valid?, good.errors.full_messages.inspect

    other = rooms(:two).messages.build(user: users(:two), body: "Across rooms", reply_to: parent)
    assert_not other.valid?
    assert_match(/same conversation/, other.errors.full_messages.to_sentence)

    missing = rooms(:one).messages.build(user: users(:one), body: "Missing parent", reply_to_id: 999_999_999)
    assert_not missing.valid?
  end

  test "deleting a parent retains replies and clears their reference" do
    parent = rooms(:one).messages.create!(user: users(:one), body: "Original")
    reply = rooms(:one).messages.create!(user: users(:one), body: "Response", reply_to: parent)
    parent.destroy!
    assert Message.exists?(reply.id)
    assert_nil reply.reload.reply_to_id
  end

  test "rejects messages from users not in the room" do
    room = Room.create!(name: "restricted-model-test")
    message = room.messages.build(user: users(:one), body: "hello")
    assert_not message.valid?
    assert_includes message.errors[:room], "is not accessible"
  end

  test "requires text or attachment" do
    message = rooms(:one).messages.build(user: users(:one), body: "")
    assert_not message.valid?
    assert_includes message.errors[:base], "Message cannot be blank"
  end

  test "enforces message length" do
    message = rooms(:one).messages.build(user: users(:one), body: "a" * 5001)
    assert_not message.valid?
    assert message.errors[:body].any?
  end

  test "valid member can compose normal message" do
    message = rooms(:one).messages.build(user: users(:one), body: "normal message")
    assert message.valid?, message.errors.full_messages.inspect
  end

  test "public message fanout ignores a departed member even when room association was cached" do
    alice, bob = users(:one), users(:two)
    room = Room.create!(name: "cached-membership-fanout")
    room.joinables.create!(user: alice)
    room.joinables.create!(user: bob)

    before_leave = room.messages.create!(user: bob, body: "Recipient still joined")
    assert Notification.exists?(user: alice, message: before_leave)
    room.joined_users.load
    assert room.association(:joined_users).loaded?

    # Simulate membership revocation through a separate request/process:
    # the old Room instance deliberately retains stale recipient objects.
    room.joinables.where(user: alice).delete_all
    assert_not room.accessible_to?(alice)
    assert room.association(:joined_users).loaded?

    after_leave = room.messages.create!(user: bob, body: "Recipient no longer joined")
    assert_nil Notification.find_by(user: alice, message: after_leave),
      "Former members must never be notified from a cached association"
    assert_not Room.find(room.id).joined_users.include?(alice)
  end

  test "message fanout excludes cohort-quarantined historical room recipients" do
    owner, customer = users(:one), users(:two)
    outsider = User.create!(email: "cohort-fanout-outsider@example.test",
      password: "secure-password-123")
    legacy = Room.create!(name: "cohort-fanout-legacy-room")
    [owner, customer, outsider].each { |user| legacy.joinables.create!(user: user) }
    message = legacy.messages.create!(user: owner, body: "Historical public message")
    exact = Room.create_private_room([owner, customer],
      "private_#{[owner.id, customer.id].sort.join('_')}")

    previous = ENV[PilotCohortAccess::ENV_KEY]
    ENV[PilotCohortAccess::ENV_KEY] = "#{exact.id}:#{owner.id}:#{customer.id}"
    begin
      assert_equal [], message.send(:broadcast_recipients)
    ensure
      ENV[PilotCohortAccess::ENV_KEY] = previous
    end
  end

  test "a joinable association alone cannot access private room" do
    room = Room.create!(name: "private-model-test", is_private: true)
    room.joinables.create!(user: users(:one))
    message = room.messages.build(user: users(:one), body: "private")
    assert_not message.valid?
  end
end
