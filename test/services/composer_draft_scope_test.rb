require "test_helper"

class ComposerDraftScopeTest < ActiveSupport::TestCase
  test "namespace is stable for authorized reloads and isolated by actor session room and membership" do
    jack, eric = users(:one), users(:two)
    room = Room.create!(name: "Draft scope staging diagnostics")
    membership = room.joinables.create!(user: jack)
    room.joinables.create!(user: eric)
    other = Room.create!(name: "Draft scope catalogue review")
    other.joinables.create!(user: jack)
    session = {}
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      first = context(session, jack, room)
      assert_match(/\A[0-9a-f]{32}\z/, first.fetch(:scope))
      assert_match(/\A[0-9a-f]{64}\z/, first.fetch(:room_binding))
      assert_equal jack.id, first.fetch(:actor_id)
      assert_equal room.id, first.fetch(:room_id)
      assert_equal first, context(session, jack, room)
      other_context = context(session, jack, other)
      assert_equal first.fetch(:scope), other_context.fetch(:scope)
      refute_equal first.fetch(:room_binding), other_context.fetch(:room_binding)
      refute_equal first.fetch(:scope), context({}, jack, room).fetch(:scope)

      membership.destroy!
      assert_nil context(session, jack, room)
      room.joinables.create!(user: jack)
      rejoined = context(session, jack, room)
      assert_equal first.fetch(:scope), rejoined.fetch(:scope)
      refute_equal first.fetch(:room_binding), rejoined.fetch(:room_binding)

      eric_context = context(session, eric, room)
      refute_equal first.fetch(:scope), eric_context.fetch(:scope)
      refute_equal first.fetch(:room_binding), eric_context.fetch(:room_binding)
      ComposerDraftScope.clear(session)
      refute session.key?(ComposerDraftScope::SESSION_KEY)
      refute_equal eric_context.fetch(:scope), context(session, eric, room).fetch(:scope)
    end
  end

  test "wrong membership type anonymous and malformed session never authorize a draft context" do
    jack, eric = users(:one), users(:two)
    room = Room.create!(name: "Private draft scope review", kind: "private_group",
      is_private: true, owner: jack)
    room.participants.create!(user: jack, group_role: "owner")
    room.joinables.create!(user: eric)
    session = {}
    assert_nil context(session, nil, room)
    assert_nil context(session, eric, room)
    assert_empty session
    session[ComposerDraftScope::SESSION_KEY] = { "actor_id" => jack.id.to_s, "nonce" => "invalid" }
    first = context(session, jack, room)
    assert_match(/\A[0-9a-f]{32}\z/, first.fetch(:scope))
    membership = room.participants.create!(user: eric, group_role: "member")
    eric_session = {}
    eric_context = context(eric_session, eric, room)
    membership.destroy!
    assert_nil context(eric_session, eric, room)
    room.participants.create!(user: eric, group_role: "member")
    rejoined = context(eric_session, eric, room)
    assert_equal eric_context.fetch(:scope), rejoined.fetch(:scope)
    refute_equal eric_context.fetch(:room_binding), rejoined.fetch(:room_binding)
  end

  private

  def context(session, actor, room)
    ComposerDraftScope.for_room(session: session, actor: actor, room: room)
  end
end
