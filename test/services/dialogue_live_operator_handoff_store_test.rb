# frozen_string_literal: true

require "test_helper"

class DialogueLiveOperatorHandoffStoreTest < ActiveSupport::TestCase
  test "handoff persistence is unavailable outside production" do
    owner = users(:one)
    peer = users(:two)
    room = Room.create_private_room([owner, peer], "private_#{[owner.id, peer.id].sort.join('_')}")
    assert_no_difference "AiDialogueLiveOperatorHandoff.count" do
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        AiWorkspace::DialogueLiveOperatorHandoffStore.new.record!(
          actor: owner, room: room, prepared: Object.new,
          response_hmac: "a" * 64, reason: :human_takeover
        )
      end
    end
  end

  test "arbitrary reasons are rejected before persistence" do
    owner = users(:one)
    peer = users(:two)
    room = Room.create_private_room([owner, peer], "private_#{[owner.id, peer.id].sort.join('_')}")
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      assert_no_difference "AiDialogueLiveOperatorHandoff.count" do
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          AiWorkspace::DialogueLiveOperatorHandoffStore.new.record!(
            actor: owner, room: room, prepared: Object.new,
            response_hmac: "a" * 64, reason: :send
          )
        end
      end
    end
  end
end
