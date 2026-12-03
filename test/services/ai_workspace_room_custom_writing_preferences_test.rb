# frozen_string_literal: true

require "test_helper"

class AiWorkspaceRoomCustomWritingPreferencesTest < ActiveSupport::TestCase
  setup do
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @service = AiWorkspace::RoomCustomWritingPreferences
    @custom = { profile_id: nil, writing_style: "technical_summary", language: "ru", tone: "warm" }
    @business = { profile_id: "business", writing_style: "professional_client_reply",
      language: "en", tone: "professional" }
  end

  test "read is non-mutating, explicit Custom survives named profile and reset" do
    assert_no_difference ["AiRoomCustomWritingPreference.count", "AiRoomWritingPreference.count",
      "Message.count", "AiUsageReservation.count", "AiRoomContextConsent.count"] do
      assert_equal({ configured: false, preference: nil, revision: 0 }, read(@alice))
    end
    active = AiRoomWritingPreference.create!(room: @room, user: @alice, **@business)
    assert_no_difference ["Message.count", "AiUsageReservation.count", "AiRoomContextConsent.count"] do
      assert_equal({ configured: true, preference: @custom, revision: 1 }, write(@alice, 0))
    end
    assert_equal @business, active.reload.public_snapshot
    assert_equal @business, AiWorkspace::WritingPreferenceResolver.for(user: @alice, room: @room).effective
    active.destroy!
    assert_equal @custom, read(@alice).fetch(:preference)
    assert_not_equal "room", AiWorkspace::WritingPreferenceResolver.for(user: @alice, room: @room).source
  end

  test "separate user and room scope, stale revision conflicts, identical writes idempotent" do
    assert_equal 1, write(@alice, 0)[:revision]
    assert_equal 1, write(@alice, 1)[:revision]
    assert_equal 2, write(@alice, 1, @custom.merge(language: "hy"))[:revision]
    assert_raises(AiWorkspace::RoomCustomWritingPreferences::Conflict) { write(@alice, 1) }
    assert_equal "hy", read(@alice)[:preference][:language]
    assert_equal 0, read(@bob)[:revision]
    assert_equal 1, write(@bob, 0, @custom.merge(language: "es"))[:revision]
    other = Room.create!(name: "Separate Custom room", is_private: false, kind: "public_room")
    other.joinables.create!(user: @alice)
    assert_equal 0, @service.read(room: other, actor: @alice)[:revision]
    assert_equal "hy", read(@alice)[:preference][:language]
    assert_equal "es", read(@bob)[:preference][:language]
  end

  test "outsiders and revoked actors cannot read or write" do
    outsider = User.create!(email: "custom-slot-outsider@example.test", password: "password123")
    write(@alice, 0)
    assert_raises(AiWorkspace::Errors::Unauthorized) { read(outsider) }
    assert_raises(AiWorkspace::Errors::Unauthorized) { write(outsider, 0) }
    @room.participants.where(user: @alice).delete_all
    assert_raises(AiWorkspace::Errors::Unauthorized) { read(@alice) }
    assert_raises(AiWorkspace::Errors::Unauthorized) { write(@alice, 1) }
    assert_equal 1, AiRoomCustomWritingPreference.count
    assert_equal 0, read(@bob)[:revision]
  end

  test "only complete allowlisted Custom snapshots and integer revisions are accepted" do
    assert_no_difference "AiRoomCustomWritingPreference.count" do
      [@business, @custom.merge(language: "xx"), @custom.merge(tone: "admin"),
        @custom.merge(user_id: @bob.id), @custom.except(:profile_id),
        @custom.merge(writing_style: "translate_preserving_tone")].each do |invalid|
        assert_raises(AiWorkspace::Errors::InvalidPreset) { write(@alice, 0, invalid) }
      end
      assert_raises(AiWorkspace::Errors::InvalidPreset) { write(@alice, "0") }
      assert_raises(AiWorkspace::Errors::InvalidPreset) { write(@alice, -1) }
    end
  end

  private

  def read(actor)
    @service.read(room: @room, actor: actor)
  end

  def write(actor, revision, attributes = @custom)
    @service.write(room: @room, actor: actor, attributes: attributes, expected_revision: revision)
  end
end
