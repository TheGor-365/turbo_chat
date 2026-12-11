# frozen_string_literal: true

module AiWorkspace
  # DIA1a: metadata-only read-only gate. Deliberately restrict first slice to
  # direct conversations and human inbound events. Existing room consent is
  # for manual AI; even a candidate here has NO automation consent or authority.
  class DialogueEligibility
    Decision = Struct.new(:status, :reason, :policy_revision, :message_id,
      keyword_init: true)

    def check(policy:, actor:, room:, source_message_id:, expected_revision:)
      return decision(:blocked, :invalid_policy) unless policy.is_a?(DialoguePolicy)
      unless actor.is_a?(User) && actor.persisted? && room.is_a?(Room) &&
          room.persisted? && policy.actor_id == actor.id && policy.room_id == room.id
        return decision(:blocked, :scope_mismatch)
      end
      return decision(:blocked, :stale_policy) unless expected_revision.eql?(policy.revision)

      ActiveRecord::Base.uncached do
        current_room = Room.find_by(id: room.id)
        unless current_room&.accessible_to?(actor)
          return decision(:blocked, :membership_required)
        end
        return decision(:off, :policy_off, policy) if policy.off?
        unless current_room.direct_message?
          return decision(:blocked, :unsupported_room, policy)
        end
        unless source_message_id.instance_of?(Integer) && source_message_id.positive?
          return decision(:blocked, :invalid_event, policy)
        end

        # No message body or attachments are loaded into the eligibility check.
        message = current_room.messages.select(:id, :user_id, :created_at, :ai_assisted, :origin)
          .find_by(id: source_message_id)
        return decision(:blocked, :invalid_event, policy) unless message
        if message.user_id == actor.id || message.ai_assisted? || ![nil, "manual"].include?(message.origin)
          return decision(:blocked, :not_human_inbound, policy)
        end
        unless policy.allowed_peer_ids == [message.user_id] &&
            current_room.participants.distinct.pluck(:user_id).sort == [actor.id, message.user_id].sort
          return decision(:blocked, :peer_not_allowed, policy)
        end
        if message.created_at < policy.enabled_at || policy.enabled_at > Time.current
          return decision(:blocked, :event_outside_policy, policy)
        end

        if policy.configuration &&
            (!policy.configuration.schedule.open_at?(message.created_at) ||
             !policy.configuration.schedule.open_at?(Time.current))
          return decision(:blocked, :outside_working_hours, policy)
        end

        PersonalEnablement.authorize!(actor: actor)
        RoomContextAccess.new.authorize!(room: current_room, actor: actor)
        unless goal_current?(policy, actor, current_room)
          return decision(:blocked, :goal_changed, policy)
        end

        # Not a dispatch permit: scheduling, limits, durable current revision,
        # automation-specific consent, ledger, output validation and Send
        # authorization are intentionally not implemented in this slice.
        decision(:dry_run_candidate, :offline_only, policy, message.id)
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired
      decision(:blocked, :permission_required, policy)
    end

    private

    def goal_current?(policy, actor, room)
      configuration = policy.configuration
      if configuration&.product_goal_source == DialogueConfiguration::SHARED_GOAL
        return false unless configuration.instruction_revision == policy.goal_revision
        goal = RoomInstructionGoal.load!(room: room, actor: actor, expected_revision: policy.goal_revision)
        return goal.sha256 == configuration.instruction_sha256
      end
      AiConversationGoal.exists?(room: room, user: actor, active: true, revision: policy.goal_revision)
    rescue Errors::InvalidSelection
      false
    end

    def decision(status, reason, policy = nil, message_id = nil)
      Decision.new(status: status, reason: reason,
        policy_revision: policy&.revision, message_id: message_id).freeze
    end
  end
end
