# frozen_string_literal: true

require "test_helper"

class AiWorkspaceDialoguePolicyStoreTest < ActiveSupport::TestCase
  def setup
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer],
      "private_#{[@owner.id, @peer.id].sort.join('_')}")
    [@owner, @peer].each do |user|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
    end
    AiConversationGoal.create!(room: @room, user: @owner, revision: 1, active: true,
      purpose: "Investigate staging order validation without committing to an unapproved price.")
    @store = AiWorkspace::DialoguePolicyStore.new
  end

  def publish(**changes)
    @store.publish!(**{actor: @owner, room: @room, expected_revision: 0,
      mode: "suggest", confirmed: true, allowed_peer_ids: [@peer.id],
      max_spend_ticks: 1_000_000_000, max_turns: 2,
      max_duration_seconds: 300, goal_revision: 1}.merge(changes))
  end

  def consent(**changes)
    @store.record_peer_consent!(**{actor: @peer, room: @room, owner_id: @owner.id,
      expected_revision: 1, expected_event_id: nil, granted: true,
      confirmed: true}.merge(changes))
  end

  def inbound
    @room.messages.create!(user: @peer,
      body: "The staging POST /orders returns HTTP 422. The USD 1,200 estimate is not approved.")
  end

  def check(message, revision: 1)
    @store.check_current(actor: @owner, room: @room, source_message_id: message.id,
      expected_revision: revision)
  end

  test "default off and configuration is durable auditable and never dispatches" do
    assert_equal "off", @store.read(actor: @owner, room: @room).mode
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      assert_difference "AiDialoguePolicyRevision.count", 1 do
        assert_equal 1, publish.revision
      end
      assert_equal "suggest", AiWorkspace::DialoguePolicyStore.new.read(actor: @owner, room: @room).mode
      assert_equal "off", @store.read(actor: @peer, room: @room).mode
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { publish }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { publish(expected_revision: 1, confirmed: false) }
    end
    message = inbound
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      assert_equal :automation_consent_required, check(message).reason
      event = consent
      assert_equal :dry_run_candidate, check(message).status
      assert_equal :offline_only, check(message).reason
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { consent }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { consent(actor: @owner) }
      consent(granted: false, expected_event_id: event)
      assert_equal :automation_consent_required, check(message).reason
      assert_equal 2, AiDialogueConsentEvent.count
      assert_equal 2, publish(expected_revision: 1, mode: "off").revision
      assert_equal :stale_policy, check(message).reason
      assert_equal :off, check(message, revision: 2).status
      assert_equal %w[suggest off], AiDialoguePolicyRevision.order(:revision).pluck(:mode)
      assert_raises(ActiveRecord::ReadOnlyRecord) { AiDialoguePolicyRevision.first.update!(mode: "off") }
    end
  end

  test "new policy revision never inherits peer grant and a pre-policy event is refused" do
    old_message = inbound
    travel 1.second do
      publish
      consent
      assert_equal :event_outside_policy, check(old_message).reason
      publish(expected_revision: 1, mode: "auto_limited", max_turns: 1)
      message = inbound
      assert_equal :stale_policy, check(message).reason
      assert_equal :automation_consent_required, check(message, revision: 2).reason
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { consent }
      consent(expected_revision: 2)
      assert_equal :dry_run_candidate, check(message, revision: 2).status
    end
  end

  test "manual context revocation and regrant invalidates the stored policy" do
    publish
    consent
    message = inbound
    assert_equal :dry_run_candidate, check(message).status
    travel 1.second do
      grant = AiRoomContextConsent.find_by!(room: @room, user: @peer)
      grant.revoke!
      assert_equal :policy_dependencies_changed, check(message).reason
      grant.grant!
      assert_equal :policy_dependencies_changed, check(message).reason
    end
  end

  test "peer membership deletion and rejoin cannot revive old consent" do
    publish
    consent
    message = inbound
    @room.participants.find_by!(user: @peer).destroy!
    assert_equal :policy_dependencies_changed, check(message).reason
    @room.participants.create!(user: @peer)
    assert_equal :policy_dependencies_changed, check(message).reason
    assert_raises(AiWorkspace::Errors::Unauthorized) { consent }
  end

  test "public scope and unrelated peer selection are rejected" do
    assert_raises(AiWorkspace::Errors::Unauthorized) { publish(room: rooms(:one)) }
    assert_raises(AiWorkspace::Errors::Unauthorized) { publish(allowed_peer_ids: [@peer.id + @owner.id + 1]) }
    assert_equal 0, AiDialoguePolicyRevision.count
  end
end
