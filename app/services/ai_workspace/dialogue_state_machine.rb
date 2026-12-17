# frozen_string_literal: true

module AiWorkspace
  # DIA2a: immutable OFFLINE transition contract. A transition is not proof
  # that a job ran, a provider was called, a payment happened or a message
  # was sent. Durable storage and trusted execution evidence belong to DIA2b/3.
  class DialogueStateMachine
    VERSION = 1
    TERMINAL_STATES = %i[simulation_completed paused escalated failed].freeze
    STOP_EVENTS = {pause: :paused, escalate: :escalated, fail: :failed}.freeze
    TRANSITIONS = {
      received: {eligibility_passed: :eligible},
      eligible: {plan_queue: :queue_planned},
      queue_planned: {plan_context: :context_planned},
      context_planned: {policy_checked: :policy_checked},
      policy_checked: {plan_suggestion: :awaiting_approval, plan_generation: :generation_planned},
      awaiting_approval: {simulate_review: :validation_pending},
      generation_planned: {simulate_result: :validation_pending},
      validation_pending: {simulate_validation: :validated},
      validated: {finish_simulation: :simulation_completed}
    }.transform_values(&:freeze).freeze

    attr_reader :actor_id, :room_id, :policy_revision, :source_message_id,
      :mode, :state, :sequence, :stop_reason

    def self.start(policy:, source_message_id:)
      unless policy.instance_of?(DialoguePolicy) && !policy.off? &&
          policy.configuration && source_message_id.instance_of?(Integer) && source_message_id.positive?
        raise Errors::InvalidSelection, "Invalid dialogue simulation."
      end
      new(actor_id: policy.actor_id, room_id: policy.room_id,
        policy_revision: policy.revision, source_message_id: source_message_id,
        mode: policy.mode, state: :received, sequence: 0, stop_reason: nil)
    end

    def terminal?
      TERMINAL_STATES.include?(state)
    end

    def transition(event:, expected_sequence:, expected_policy_revision:, reason: nil)
      unless expected_sequence.eql?(sequence) && expected_policy_revision.eql?(policy_revision) && !terminal?
        raise Errors::InvalidSelection, "Stale or terminal dialogue simulation."
      end

      target = STOP_EVENTS[event]
      if target
        unless reason.instance_of?(String) && DialogueConfiguration::REQUIRED_ESCALATIONS.include?(reason)
          raise Errors::InvalidSelection, "Explicit stop reason required."
        end
      else
        raise Errors::InvalidSelection unless reason.nil?
        target = TRANSITIONS.fetch(state, {})[event]
        if target.nil? || (event == :plan_suggestion && mode != "suggest") ||
            (event == :plan_generation && mode == "suggest")
          raise Errors::InvalidSelection, "Invalid dialogue transition."
        end
      end

      self.class.send(:new, actor_id: actor_id, room_id: room_id,
        policy_revision: policy_revision, source_message_id: source_message_id,
        mode: mode, state: target, sequence: sequence + 1, stop_reason: reason)
    end

    private

    def initialize(actor_id:, room_id:, policy_revision:, source_message_id:,
        mode:, state:, sequence:, stop_reason:)
      @actor_id, @room_id, @policy_revision = actor_id, room_id, policy_revision
      @source_message_id, @mode, @state, @sequence = source_message_id, mode, state, sequence
      @stop_reason = stop_reason&.dup&.freeze
      freeze
    end

    private_class_method :new
  end
end
