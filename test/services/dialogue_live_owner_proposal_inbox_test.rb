# frozen_string_literal: true

require "test_helper"

class DialogueLiveOwnerProposalInboxTest < ActiveSupport::TestCase
  def setup
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer],
      "private_#{[@owner.id, @peer.id].sort.join('_')}")
    @proposal = AiDialogueLiveOwnerProposal.new(
      id: 71, room_id: @room.id, owner_id: @owner.id,
      status: "pending", candidate_body: "Exact owner FAQ answer.",
      source_message_id: 91, policy_revision: 3, knowledge_asset_revision: 4,
      created_at: Time.utc(2026, 12, 26), reviewed_at: nil
    )
    @inbox = AiWorkspace::DialogueLiveOwnerProposalInbox.new
  end

  test "accept records an explicit owner review but never grants Send authority" do
    with_review_context(current: true) do
      item = @inbox.decide!(actor: @owner, room: @room, proposal_id: 71,
        decision: "accept", expected_status: "pending")
      assert_equal "accepted", item.fetch(:status)
      assert_equal "Exact owner FAQ answer.", item.fetch(:candidate_body)
      assert_equal false, item.fetch(:paid_authorized)
      assert_equal false, item.fetch(:send_authorized)
      assert @proposal.reviewed_at.present?
    end
  end

  test "reject terminalizes the exact live FIFO head as human takeover without Send authority" do
    terminalizations = []
    journal = Object.new
    journal.define_singleton_method(:terminalize_rejected_live_proposal!) do |**attributes|
      terminalizations << attributes
    end
    AiWorkspace::DialogueSimulationJournal.stub(:new, journal) do
      with_review_context(current: true) do
        item = @inbox.decide!(actor: @owner, room: @room, proposal_id: 71,
          decision: "reject", expected_status: "pending")
        assert_equal "rejected", item.fetch(:status)
        assert_equal false, item.fetch(:send_authorized)
      end
    end
    assert_equal [{actor: @owner, room: @room, proposal_id: 71}], terminalizations
  end

  test "changed evidence is marked stale instead of being accepted or rejected" do
    with_review_context(current: false) do
      item = @inbox.decide!(actor: @owner, room: @room, proposal_id: 71,
        decision: "accept", expected_status: "pending")
      assert_equal "stale", item.fetch(:status)
      assert_equal false, item.fetch(:send_authorized)
    end
  end

  test "a previously reviewed proposal cannot be reviewed again" do
    @proposal.status = "accepted"
    @proposal.reviewed_at = Time.current
    with_review_context(current: true) do
      assert_raises(AiWorkspace::DialogueLiveOwnerProposalInbox::Conflict) do
        @inbox.decide!(actor: @owner, room: @room, proposal_id: 71,
          decision: "reject", expected_status: "pending")
      end
    end
  end

  test "only explicit accept or reject decisions are valid" do
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        @inbox.decide!(actor: @owner, room: @room, proposal_id: 71,
          decision: "send", expected_status: "pending")
      end
    end
  end

  private

  def with_review_context(current:)
    room_relation = Object.new
    room_relation.instance_variable_set(:@room, @room)
    room_relation.define_singleton_method(:find_by) { |**_kwargs| @room }
    user_relation = Object.new
    user_relation.instance_variable_set(:@owner, @owner)
    user_relation.define_singleton_method(:find) { |_id| @owner }
    proposal_relation = Object.new
    proposal_relation.instance_variable_set(:@proposal, @proposal)
    proposal_relation.define_singleton_method(:lock) { self }
    proposal_relation.define_singleton_method(:find_by) { |**_kwargs| @proposal }

    @proposal.stub(:update!, ->(attributes = nil, **kwargs) { @proposal.assign_attributes(attributes || kwargs); true }) do
      Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
        Room.stub(:lock, room_relation) do
          User.stub(:lock, user_relation) do
            AiDialogueLiveOwnerProposal.stub(:where, proposal_relation) do
              AiWorkspace::DialoguePilotScope.stub(:authorize!, true) do
                @inbox.stub(:current?, current) { yield }
              end
            end
          end
        end
      end
    end
  end
end
