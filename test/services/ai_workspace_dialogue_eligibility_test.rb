# frozen_string_literal: true

require "test_helper"

class AiWorkspaceDialogueEligibilityTest < ActiveSupport::TestCase
  def setup
    @actor, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@actor, @peer],
      "private_#{[@actor.id, @peer.id].sort.join('_')}")
    @enabled_at = 1.minute.ago
    @incoming = @room.messages.create!(user: @peer,
      body: "Rails POST /orders returns HTTP 422 in staging. The USD 1,200 estimate is not approved.")
    [@actor, @peer].each do |user|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
    end
    AiConversationGoal.create!(room: @room, user: @actor, active: true, revision: 1,
      purpose: "Clarify staging validation without promising price or production delivery.")
    @service = AiWorkspace::DialogueEligibility.new
  end

  def policy(**changes)
    AiWorkspace::DialoguePolicy.new(**{
      actor_id: @actor.id, room_id: @room.id, revision: 2, mode: "suggest",
      enabled_at: @enabled_at, allowed_peer_ids: [@peer.id], max_spend_ticks: 1_000_000_000,
      max_turns: 2, max_duration_seconds: 300, goal_revision: 1
    }.merge(changes))
  end

  def check(config = policy, **changes)
    @service.check(**{policy: config, actor: @actor, room: @room,
      source_message_id: @incoming.id, expected_revision: config.revision}.merge(changes))
  end

  test "default is off and all configured modes remain offline candidates only" do
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      off = AiWorkspace::DialoguePolicy.new(actor_id: @actor.id, room_id: @room.id)
      assert_equal :off, check(off).status
      %w[suggest auto_limited autonomous].each do |mode|
        config = policy(mode: mode)
        result = check(config)
        assert_equal :dry_run_candidate, result.status
        assert_equal :offline_only, result.reason
        assert_equal @incoming.id, result.message_id
        assert_equal 2, result.policy_revision
        assert result.frozen?
        assert config.frozen?
        assert config.allowed_peer_ids.frozen?
      end
    end
  end

  test "active configuration refuses missing bounds duplicate peers and unknown modes" do
    [
      {mode: "unrestricted"}, {revision: 0}, {max_spend_ticks: 0},
      {max_turns: nil}, {max_duration_seconds: -1}, {goal_revision: nil},
      {allowed_peer_ids: []}, {allowed_peer_ids: [@actor.id]},
      {allowed_peer_ids: [@peer.id, @peer.id]}, {enabled_at: nil}
    ].each do |changes|
      assert_raises(AiWorkspace::Errors::InvalidSelection) { policy(**changes) }
    end
  end

  test "wrong scope stale revision missing events own messages and AI messages fail closed" do
    own = @room.messages.create!(user: @actor,
      body: "Please send the staging validation steps before discussing delivery.")
    generated = @room.messages.create!(user: @peer, ai_assisted: true, origin: "ai_generated",
      body: "Please confirm whether the HTTP 422 occurs for quantity zero.")
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      assert_equal :scope_mismatch, check(policy, actor: @peer).reason
      assert_equal :scope_mismatch, check(policy(room_id: @room.id + 1)).reason
      assert_equal :stale_policy, check(policy, expected_revision: 1).reason
      assert_equal :invalid_event, check(policy, source_message_id: -1).reason
      assert_equal :not_human_inbound, check(policy, source_message_id: own.id).reason
      assert_equal :not_human_inbound, check(policy, source_message_id: generated.id).reason
      assert_equal :event_outside_policy, check(policy(enabled_at: 1.second.from_now)).reason
      assert_equal :goal_changed, check(policy(goal_revision: 2)).reason
    end
  end

  test "current consent and personal enablement are checked on every attempt" do
    config = policy
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      assert_equal :dry_run_candidate, check(config).status
      grant = AiRoomContextConsent.find_by!(room: @room, user: @peer)
      grant.revoke!
      assert_equal :permission_required, check(config).reason
      grant.grant!
      setting = AiWorkspace::PersonalEnablement.read(actor: @actor)
      AiWorkspace::PersonalEnablement.write(actor: @actor, enabled: false, expected_revision: setting.revision)
      assert_equal :permission_required, check(config).reason
    end
  end
end
