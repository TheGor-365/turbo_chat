# frozen_string_literal: true

require "test_helper"

class DialogueLiveRejectedProposalResolutionTest < ActiveSupport::TestCase
  test "only a rejected proposal on the exact settled FIFO head becomes terminal human takeover" do
    owner = users(:one)
    peer = users(:two)
    room = Room.create_private_room([owner, peer], "private_#{[owner.id, peer.id].sort.join('_')}")
    proposal = Struct.new(:status, :ai_dialogue_simulation_id).new("rejected", 71)
    run = Struct.new(:id).new(71)
    machine = Struct.new(:state, :sequence).new(:generation_planned, 5)
    journal = AiWorkspace::DialogueSimulationJournal.new
    relation = Object.new
    relation.define_singleton_method(:lock) { self }
    relation.define_singleton_method(:find_by) { |**_kwargs| proposal }
    users = Object.new
    users.define_singleton_method(:find_by) { |**_kwargs| owner }

    appended = []
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      journal.stub(:with_room, ->(_actor, _room, &block) { block.call(room) }) do
        AiWorkspace::DialoguePilotScope.stub(:authorize!, true) do
          User.stub(:lock, users) do
            AiDialogueLiveOwnerProposal.stub(:where, relation) do
              journal.stub(:pilot_claim_head, [run, machine, Object.new, Object.new]) do
                journal.stub(:append!, ->(actual_run, actual_machine, event, reason:) {
                  appended << [actual_run.id, actual_machine.state, event, reason]
                  Struct.new(:sequence).new(6)
                }) do
                  result = journal.terminalize_rejected_live_proposal!(
                    actor: owner, room: room, proposal_id: 71)
                  assert_equal :escalated, result.fetch(:status)
                  assert_equal 71, result.fetch(:run_id)
                  assert_equal 6, result.fetch(:sequence)
                end
              end
            end
          end
        end
      end
    end

    assert_equal [[71, :generation_planned, :escalate, "human_takeover"]], appended
  end

  test "a rejected proposal cannot terminalize a different FIFO head" do
    owner = users(:one)
    peer = users(:two)
    room = Room.create_private_room([owner, peer], "private_#{[owner.id, peer.id].sort.join('_')}")
    proposal = Struct.new(:status, :ai_dialogue_simulation_id).new("rejected", 71)
    run = Struct.new(:id).new(72)
    machine = Struct.new(:state, :sequence).new(:generation_planned, 5)
    journal = AiWorkspace::DialogueSimulationJournal.new
    relation = Object.new
    relation.define_singleton_method(:lock) { self }
    relation.define_singleton_method(:find_by) { |**_kwargs| proposal }
    users = Object.new
    users.define_singleton_method(:find_by) { |**_kwargs| owner }

    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      journal.stub(:with_room, ->(_actor, _room, &block) { block.call(room) }) do
        AiWorkspace::DialoguePilotScope.stub(:authorize!, true) do
          User.stub(:lock, users) do
            AiDialogueLiveOwnerProposal.stub(:where, relation) do
              journal.stub(:pilot_claim_head, [run, machine, Object.new, Object.new]) do
                journal.stub(:append!, ->(*) { flunk "must not append a terminal event" }) do
                  assert_raises(AiWorkspace::Errors::InvalidSelection) do
                    journal.terminalize_rejected_live_proposal!(actor: owner, room: room, proposal_id: 71)
                  end
                end
              end
            end
          end
        end
      end
    end
  end
end
