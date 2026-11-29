require "test_helper"

class AiWorkspaceContextualDraftPreflightTest < ActiveSupport::TestCase
  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @grant = AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob)
    @grant.grant!
    @source = @room.messages.create!(user: @bob, body: "Orders quantity investigation; Friday not approved.")
    @prepared = AiWorkspace::OwnDraftPreflight.new.prepare(actor: @alice, room: @room,
      draft_text: "orders quantity review. friday not confirmed.", preset_id: "polish_clarity",
      approved_preview: true)
    @service = AiWorkspace::ContextualDraftPreflight.new
  end

  def prepare
    @service.prepare(actor: @alice, room: @room, prepared: @prepared)
  end

  def revalidate(snapshot)
    @service.revalidate!(snapshot: snapshot, actor: @alice, room: @room, prepared: @prepared)
  end

  test "stable authorized snapshot is reproducible without spending or sending" do
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      snapshot = prepare
      assert_equal [@source.id], snapshot.bundle.source_ids
      assert snapshot.input
      assert snapshot.frozen?
      assert_equal snapshot, revalidate(snapshot)
    end
  end

  test "changed message or revoked grant invalidates the prior snapshot" do
    snapshot = prepare
    @source.update!(body: "Orders quantity investigation; Monday not approved.")
    assert_raises(AiWorkspace::Errors::InvalidSelection) { revalidate(snapshot) }
    current = prepare
    @grant.revoke!
    assert_raises(AiWorkspace::Errors::InvalidSelection) { revalidate(current) }
    empty = prepare
    assert_empty empty.bundle.rows
    assert_nil empty.input
  end

  test "personal OFF blocks preparation and previously prepared snapshot" do
    snapshot = prepare
    AiWorkspace::PersonalEnablement.write(actor: @alice, enabled: false,
      expected_revision: snapshot.personal_revision)
    assert_raises(AiWorkspace::Errors::ConsentRequired) { prepare }
    assert_raises(AiWorkspace::Errors::ConsentRequired) { revalidate(snapshot) }
  end
end
