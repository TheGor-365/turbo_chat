# frozen_string_literal: true

require "test_helper"

class DialogueLiveOwnerProposalStoreTest < ActiveSupport::TestCase
  test "owner proposal persistence is unavailable outside production and cannot be forged by preview" do
    owner, peer = users(:one), users(:two)
    room = Room.create_private_room([owner, peer], "proposal_guard_#{[owner.id, peer.id].sort.join('_')}")
    prepared = AiWorkspace::DialogueLiveRequestBinding::Prepared.new(
      body: "{}", scope: {}, binding: {}, metadata: {}, script: nil, source_message_id: 1,
      faq_match: AiWorkspace::DialogueLiveFaq::Match.new(
        hmac: "a" * 64, asset_id: 1, asset_revision: 1, answer: "Owner-authored answer."
      )
    )
    assert_no_difference "AiDialogueLiveOwnerProposal.count" do
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        AiWorkspace::DialogueLiveOwnerProposalStore.new.record!(
          actor: owner, room: room, prepared: prepared, response_hmac: "b" * 64
        )
      end
    end
    assert_equal false, AiDialogueLiveOwnerProposal.new(paid_authorized: false, send_authorized: false)
      .attributes.slice("paid_authorized", "send_authorized").values.any?
  end
end
