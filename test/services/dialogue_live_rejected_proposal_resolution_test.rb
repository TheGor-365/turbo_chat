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

  test "expired grant retires only a durably settled native FIFO head as permission changed" do
    journal = AiWorkspace::DialogueSimulationJournal.new
    owner, peer = users(:one), users(:two)
    room = Room.create_private_room([owner, peer], "private_#{[owner.id, peer.id].sort.join('_')}")
    run = Struct.new(:id).new(91)
    machine = Struct.new(:state, :sequence).new(:generation_planned, 5)
    grant = Object.new
    grant.define_singleton_method(:observe) { |**_attributes| {status: :expired}.freeze }
    appended = []

    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      journal.stub(:with_room, ->(_actor, _room, &block) { block.call(room) }) do
        User.stub(:lock, Object.new.tap { |relation| relation.define_singleton_method(:find_by) { |**_kwargs| owner } }) do
          AiWorkspace::DialoguePilotScope.stub(:authorize!, true) do
            journal.stub(:pilot_claim_head, [run, machine, Object.new, Object.new]) do
              journal.stub(:terminalizable_settled_hold?, true) do
                AiWorkspace::DialogueLivePaidGrant.stub(:new, grant) do
                  journal.stub(:append!, ->(_run, _machine, event, reason:) {
                    appended << [event, reason]
                    Struct.new(:sequence).new(6)
                  }) do
                    journal.stub(:stale_live_head_dependents!, true) do
                      result = journal.terminalize_obsolete_settled_head!(actor: owner, room: room)
                      assert_equal :retired, result.fetch(:status)
                      assert_equal "permission_changed", result.fetch(:reason)
                      assert_equal 6, result.fetch(:sequence)
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
    assert_equal [[:fail, "permission_changed"]], appended
  end

  test "unknown settled-head observation remains blocked and never appends a terminal event" do
    journal = AiWorkspace::DialogueSimulationJournal.new
    owner, peer = users(:one), users(:two)
    room = Room.create_private_room([owner, peer], "private_#{[owner.id, peer.id].sort.join('_')}")
    run = Struct.new(:id).new(92)
    machine = Struct.new(:state, :sequence).new(:generation_planned, 5)
    grant = Object.new
    grant.define_singleton_method(:observe) { |**_attributes| {status: :unavailable}.freeze }

    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      journal.stub(:with_room, ->(_actor, _room, &block) { block.call(room) }) do
        User.stub(:lock, Object.new.tap { |relation| relation.define_singleton_method(:find_by) { |**_kwargs| owner } }) do
          AiWorkspace::DialoguePilotScope.stub(:authorize!, true) do
            journal.stub(:pilot_claim_head, [run, machine, Object.new, Object.new]) do
              journal.stub(:terminalizable_settled_hold?, true) do
                AiWorkspace::DialogueLivePaidGrant.stub(:new, grant) do
                  journal.stub(:append!, ->(*) { flunk "unknown authority state must not terminalize" }) do
                    result = journal.terminalize_obsolete_settled_head!(actor: owner, room: room)
                    assert_equal :blocked, result.fetch(:status)
                    assert_equal false, result.fetch(:paid_authorized)
                    assert_equal false, result.fetch(:send_authorized)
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
