# frozen_string_literal: true

require "test_helper"

class DialogueLiveOperatorHandoffInboxTest < ActiveSupport::TestCase
  test "operator handoff inbox and acknowledgement are unavailable outside production" do
    owner = users(:one)
    peer = users(:two)
    room = Room.create_private_room([owner, peer], "private_#{[owner.id, peer.id].sort.join('_')}")
    inbox = AiWorkspace::DialogueLiveOperatorHandoffInbox.new
    assert_raises(AiWorkspace::Errors::Unauthorized) { inbox.list!(actor: owner, room: room) }
    assert_no_difference "AiDialogueLiveOperatorHandoff.count" do
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        inbox.acknowledge!(actor: owner, room: room, handoff_id: 1, expected_status: "pending")
      end
    end
  end

  test "handoff states and reasons remain bounded and never imply delivery authority" do
    assert_equal %w[pending acknowledged stale], AiDialogueLiveOperatorHandoff::STATUSES
    assert_includes AiDialogueLiveOperatorHandoff::REASONS, "human_takeover"
    assert_includes AiDialogueLiveOperatorHandoff::REASONS, "unverified_source_claim"
    assert_not_includes AiDialogueLiveOperatorHandoff::REASONS, "send"
  end
end
