# frozen_string_literal: true

require "test_helper"

class DialogueLiveOwnerProposalStoreTest < ActiveSupport::TestCase
  test "owner proposal persistence is unavailable outside production and cannot be forged by preview" do
    owner = users(:one)
    peer = users(:two)
    room = Room.create_private_room([owner, peer], "proposal_guard_#{[owner.id, peer.id].sort.join('_')}")
    prepared = AiWorkspace::DialogueLiveRequestBinding::Prepared.new(
      body: "{}", scope: {}, binding: {}, metadata: {}, script: nil, source_message_id: 1,
      faq_match: AiWorkspace::DialogueLiveFaq::Match.new(
        hmac: "a" * 64, asset_id: 1, asset_revision: 1, answer: "Owner-authored answer.", question: "Question?"
      )
    )
    assert_no_difference "AiDialogueLiveOwnerProposal.count" do
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        AiWorkspace::DialogueLiveOwnerProposalStore.new.record!(
          actor: owner, room: room, prepared: prepared, response_hmac: "b" * 64
        )
      end
    end
    assert_equal %w[pending accepted rejected stale], AiDialogueLiveOwnerProposal::STATUSES
  end
end
