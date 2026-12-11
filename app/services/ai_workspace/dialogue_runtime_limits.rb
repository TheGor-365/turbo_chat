# frozen_string_literal: true

module AiWorkspace
  # Read-only DIA1c3 preflight using the canonical PostgreSQL accounting
  # records. A successful result is NOT a reservation or execution permit.
  # Until the durable run journal exists, charge all unattended attempts
  # in this actor/room since activation against the revision's bounds.
  # Outstanding holds and cooldown span revisions; republishing cannot
  # erase uncertain billing or bypass the cooldown. Manual purposes remain
  # under the existing shared ledger's limits, not this dialogue quota.
  class DialogueRuntimeLimits
    PURPOSE = "reply_unattended"
    COOLDOWN_SECONDS = 60

    # The lower bound is exclusive: an event exactly max_duration_seconds
    # old is already expired. Observation lists and runtime share this cutoff.
    def self.event_cutoff(policy:, now:)
      now - policy.max_duration_seconds
    end

    def blocked_reason(policy:, actor:, room:, source_message_id:)
      with_scope(policy, actor, room) do |current|
        now = Time.current
        created_at = current.messages.where(id: source_message_id).pick(:created_at)
        next :invalid_event unless created_at && created_at >= policy.enabled_at && created_at <= now
        next :event_expired if created_at <= self.class.event_cutoff(policy: policy, now: now)

        capacity_block(policy, actor, current, now)
      end
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      :usage_unavailable
    end

    # Hypothetical next unattended attempt, independent of source identity.
    # No source eligibility, reservation or dispatch permission is implied.
    def observe_capacity(policy:, actor:, room:)
      with_scope(policy, actor, room) do |current|
        capacity_block(policy, actor, current, Time.current)
      end
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      :usage_unavailable
    end

    private

    def with_scope(policy, actor, room)
      return :scope_mismatch unless policy.is_a?(DialoguePolicy) && !policy.off? &&
        actor.is_a?(User) && actor.persisted? && actor.id == policy.actor_id &&
        room.is_a?(Room) && room.persisted? && room.id == policy.room_id

      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        return :scope_mismatch unless current&.direct_message? && current.accessible_to?(actor)
        yield current
      end
    end

    def capacity_block(policy, actor, current, now)
      scope = AiUsageReservation.where(user_id: actor.id, room_id: current.id, purpose: PURPOSE)
      # A prior unresolved call must be reconciled before another attempt,
      # even after a revision or calendar boundary. Never refund it here.
      return :outstanding_usage if scope.where(state: %w[reserved uncertain]).exists?

      # These are attempts, not delivered replies. Zero-charge attempts
      # still consume a turn. Actual overage remains in allocated_ticks.
      current_usage = scope.where("created_at >= ?", policy.enabled_at)
      return :turn_limit_reached if current_usage.count >= policy.max_turns
      if current_usage.sum(:allocated_ticks) + PostgresUsageLedger::REQUEST_TICKS > policy.max_spend_ticks
        return :spend_limit_reached
      end

      last_attempt = scope.maximum(:created_at)
      return :cooldown_active if last_attempt && now - last_attempt < COOLDOWN_SECONDS

      nil
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      :usage_unavailable
    end
  end
end
