# frozen_string_literal: true

require "test_helper"

class DialogueProductWorkerLiveTickTest < ActiveSupport::TestCase
  test "retired settled head consumes one tick and does not observe or dispatch another request" do
    owner, peer = users(:one), users(:two)
    room = Room.create_private_room([owner, peer], "private_#{[owner.id, peer.id].sort.join('_')}")
    scope = Struct.new(:fingerprint).new("scope")
    journal = Object.new
    journal.define_singleton_method(:terminalize_obsolete_settled_head!) do |**attributes|
      raise "wrong worker scope" unless attributes == {actor: owner, room: room}
      {status: :retired, paid_authorized: false, send_authorized: false}.freeze
    end
    journal.define_singleton_method(:observe_next_pilot_settled_candidate!) do |**_attributes|
      raise "retired head must stop this tick"
    end

    AiWorkspace::DialogueSimulationJournal.stub(:new, journal) do
      worker = AiWorkspace::DialogueProductWorker.new
      outcome = worker.send(:live_tick!, {actor: owner, room: room}, scope)
      assert_equal :retired, outcome.fetch(:status)
      assert_equal false, outcome.fetch(:paid_authorized)
      assert_equal false, outcome.fetch(:send_authorized)
      assert_equal false, outcome.fetch(:retry_authorized)
    end
  end
end
