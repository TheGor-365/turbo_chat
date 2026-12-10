# frozen_string_literal: true

module AiWorkspace
  # DIA5a read-only presentation snapshot. No policy mutation, history
  # materialization, prompt, provider, ledger, worker or Send permission.
  class DialogueRoomAutomationSummary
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

    def unavailable
      {runtime_status: :unavailable, configured_mode: nil,
        revision: nil, origin: :unavailable}.freeze
    end
  end
end
