# frozen_string_literal: true

module AiWorkspace
  # DIA5a read-only presentation snapshot. No policy mutation, history
  # materialization, prompt, provider, ledger, worker or Send permission.
  class DialogueRoomAutomationSummary
    # Product-facing vocabulary for a future authorized setup flow. Keep
    # the existing normal/QA presentation read separate until UI00 and
    # live setup authorization are implemented. No route calls this method.
    CONFIGURATION_STEPS = {
      policy_dependencies_changed: :review_configuration,
      configuration_required: :review_configuration,
      script_required: :review_configuration,
      automation_consent_required: :request_peer_consent,
      configuration_dependencies_changed: :review_configuration,
      outside_working_hours: :wait_for_working_hours
    }.freeze
    CAPACITY_STEPS = {
      outstanding_usage: :reconcile_usage,
      turn_limit_reached: :review_dialogue_limits,
      spend_limit_reached: :review_dialogue_limits,
      cooldown_active: :wait_for_cooldown,
      shared_budget_unavailable: :review_shared_capacity
    }.freeze

    # Observe once: financial readiness already rechecks configuration.
    # These are explanatory codes, not commands, grants or activation tokens.
    def observe_readiness(actor:, room:)
      project_observation(DialoguePolicyStore.new.observe_financial_readiness(actor: actor, room: room))
    end

    # Future normal-product caller must use this provenance-filtered read.
    # Existing synthetic observation is intentionally kept separate.
    def observe_product_readiness(actor:, room:)
      project_observation(DialoguePolicyStore.new.observe_product_financial_readiness(actor: actor, room: room))
    end

    private def project_observation(observation)
      case observation.status
      when :off
        if observation.reason == :policy_off && observation.mode == "off" &&
            observation.revision.instance_of?(Integer) && observation.revision >= 0
          return projection(:off, :policy_off, :configure_policy, :off, :not_checked, observation)
        end
      when :capacity_observed
        if observation.reason == :event_and_runtime_checks_required && active_metadata?(observation)
          return projection(:checks_observed, :runtime_unavailable, :await_runtime,
            :observed, :observed, observation)
        end
      when :blocked
        return project_blocker(observation)
      end
      unavailable_readiness(:readiness_unavailable)
    end

    def read(actor:, room:)
      return unless actor.is_a?(User) && actor.persisted? &&
        room.is_a?(Room) && room.persisted?
      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        return unless current&.direct_message? &&
          User.exists?(actor.id) && current.participants.exists?(user_id: actor.id)
        # Normal deployments reveal only the unavailable runtime state.
        # Even in test, show configuration only for the exact opted-in
        # synthetic owner/room/revision/grant, never peer policy history.
        scope = DialogueOfflineScope.current if Rails.env.test?
        return unavailable unless scope && scope.actor_id == actor.id && scope.room_id == current.id
        current.with_lock do
          return unless current.direct_message? && current.participants.lock.find_by(user_id: actor.id)
          row = DialogueOfflineScope.current_policy(scope, actor, current)
          return unavailable unless row
          policy = DialoguePolicyStore.new.read(actor: actor, room: current)
          return unavailable unless policy.revision == row.revision && policy.mode == row.mode
          {runtime_status: :unavailable, configured_mode: policy.mode,
            revision: policy.revision, origin: :offline_snapshot}.freeze
        end
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      nil
    end

    private

    def active_metadata?(observation)
      DialoguePolicy::MODES.include?(observation.mode) && observation.mode != "off" &&
        observation.revision.instance_of?(Integer) && observation.revision.positive?
    end

    def project_blocker(observation)
      reason = observation.reason
      if reason == :product_setup_required
        return projection(:blocked, :product_setup_required, :configure_policy, :unknown, :not_checked)
      end
      if [:permission_required, :scope_mismatch].include?(reason)
        return projection(:blocked, :permission_required, :none, :unknown, :not_checked)
      end
      if [:configuration_unavailable, :usage_unavailable].include?(reason)
        return unavailable_readiness(reason)
      end
      return unavailable_readiness(:readiness_unavailable) unless active_metadata?(observation)

      if CONFIGURATION_STEPS.key?(reason)
        projection(:blocked, reason, CONFIGURATION_STEPS.fetch(reason), :blocked, :not_checked, observation)
      elsif CAPACITY_STEPS.key?(reason)
        projection(:blocked, reason, CAPACITY_STEPS.fetch(reason), :observed, :blocked, observation)
      else
        unavailable_readiness(:readiness_unavailable)
      end
    end

    def unavailable_readiness(reason)
      projection(:blocked, reason, :retry_readiness, :unknown, :unknown)
    end

    def projection(status, blocker, next_step, configuration, capacity, observation = nil)
      {status: status, blocker: blocker, next_step: next_step,
        configuration_status: configuration, capacity_status: capacity,
        configured_mode: observation&.mode, revision: observation&.revision,
        runtime_status: :unavailable, activation_available: false,
        paid_authorized: false, send_authorized: false}.freeze
    end

    def unavailable
      {runtime_status: :unavailable, configured_mode: nil,
        revision: nil, origin: :unavailable}.freeze
    end
  end
end
