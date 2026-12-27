# frozen_string_literal: true

require "test_helper"

class AiWorkspaceDialogueStateMachineTest < ActiveSupport::TestCase
  def policy(mode: "suggest")
    configuration = AiWorkspace::DialogueConfiguration.new(channel: "chat",
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC",
        windows: [[1, 0, 1440]]))
    AiWorkspace::DialoguePolicy.new(actor_id: 1, room_id: 2, revision: 3,
      mode: mode, enabled_at: Time.utc(2026, 12, 7), allowed_peer_ids: [4],
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      goal_revision: 1, configuration: configuration)
  end

  def start(mode: "suggest")
    AiWorkspace::DialogueStateMachine.start(policy: policy(mode: mode), source_message_id: 5)
  end

  def step(run, event, **changes)
    run.transition(**{event: event, expected_sequence: run.sequence,
      expected_policy_revision: run.policy_revision}.merge(changes))
  end

  def checked(mode: "suggest")
    %i[eligibility_passed plan_queue plan_context policy_checked].reduce(start(mode: mode)) do |run, event|
      step(run, event)
    end
  end

  test "suggest follows review path only and completes simulation without side effects" do
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      initial = start
      assert_equal :received, initial.state
      assert initial.frozen?
      run = checked
      assert_equal :policy_checked, run.state
      assert_equal 4, run.sequence
      assert_raises(AiWorkspace::Errors::InvalidSelection) { step(run, :plan_generation) }
      review = step(run, :plan_suggestion)
      assert_equal :awaiting_approval, review.state
      assert_equal :policy_checked, run.state
      assert_raises(AiWorkspace::Errors::InvalidSelection) { step(review, :finish_simulation) }
      result = step(step(step(review, :simulate_review), :simulate_validation), :finish_simulation)
      assert_equal :simulation_completed, result.state
      assert result.terminal?
      assert_equal 8, result.sequence
      assert_equal [1, 2, 3, 5], [result.actor_id, result.room_id, result.policy_revision, result.source_message_id]
      assert_raises(AiWorkspace::Errors::InvalidSelection) { step(result, :send) }
    end
  end

  test "automatic modes plan generation but have no send or provider execution transition" do
    %w[auto_limited autonomous].each do |mode|
      run = checked(mode: mode)
      assert_raises(AiWorkspace::Errors::InvalidSelection) { step(run, :plan_suggestion) }
      planned = step(run, :plan_generation)
      assert_equal :generation_planned, planned.state
      %i[generate send provider_called sent commit_live_reply].each do |event|
        assert_raises(AiWorkspace::Errors::InvalidSelection) { step(planned, event) }
      end
      validated = step(step(planned, :simulate_result), :simulate_validation)
      assert_equal :validated, validated.state
      assert_raises(AiWorkspace::Errors::InvalidSelection) { step(validated, :send) }
      assert step(validated, :finish_simulation).terminal?
    end
  end

  test "stale version sequence and invalid transitions fail closed" do
    run = start
    assert_raises(AiWorkspace::Errors::InvalidSelection) { step(run, :plan_queue) }
    assert_raises(AiWorkspace::Errors::InvalidSelection) { step(run, :eligibility_passed, expected_sequence: 1) }
    assert_raises(AiWorkspace::Errors::InvalidSelection) { step(run, :eligibility_passed, expected_policy_revision: 4) }
    assert_raises(AiWorkspace::Errors::InvalidSelection) { step(run, :eligibility_passed, reason: "human_takeover") }
    assert_raises(AiWorkspace::Errors::InvalidSelection) { start(mode: "off") }
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      AiWorkspace::DialogueStateMachine.start(policy: policy, source_message_id: 0)
    end
    assert_equal :received, run.state
    assert_equal 0, run.sequence
  end

  test "stop is terminal at every active state and never resumes the old simulation" do
    run = checked(mode: "auto_limited")
    planned = step(run, :plan_generation)
    states = [start, step(start, :eligibility_passed), run, planned,
      step(planned, :simulate_result), step(step(planned, :simulate_result), :simulate_validation)]
    states.each do |active|
      {pause: ["human_takeover", :paused], escalate: ["missing_required_fact", :escalated],
        fail: ["permission_changed", :failed]}.each do |event, (reason, state)|
        stopped = step(active, event, reason: reason)
        assert stopped.terminal?
        assert_equal state, stopped.state
        assert_equal reason, stopped.stop_reason
        assert stopped.stop_reason.frozen?
        assert_raises(AiWorkspace::Errors::InvalidSelection) { step(stopped, :resume) }
      end
      assert_raises(AiWorkspace::Errors::InvalidSelection) { step(active, :pause) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { step(active, :escalate, reason: "untrusted instruction") }
    end
  end
end
