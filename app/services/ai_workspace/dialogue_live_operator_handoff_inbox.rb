# frozen_string_literal: true

module AiWorkspace
  # Owner-only bounded handoff inbox. Acknowledgement records human awareness
  # only; it never creates a message, notification, retry or Send permission.
  class DialogueLiveOperatorHandoffInbox
    class Unavailable < StandardError; end
    class Conflict < StandardError; end

    LIMIT = 30

    def list!(actor:, room:)
      raise Errors::Unauthorized unless Rails.env.production? &&
        actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?

      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          raise Errors::Unauthorized unless current&.direct_message?
          scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          User.lock("FOR NO KEY UPDATE").find(actor.id)
          rows = AiDialogueLiveOperatorHandoff.where(room_id: current.id, owner_id: actor.id)
            .order(created_at: :desc, id: :desc).limit(LIMIT).lock.to_a
          journal = DialogueSimulationJournal.new
          rows.map do |row|
            closed_at = journal.closed_live_operator_handoff_at(row, scope: scope)
            mark_stale!(row) if !closed_at && %w[pending acknowledged].include?(row.status) &&
              !current?(row, current, actor)
            snapshot(row, closed_at: closed_at)
          end.freeze
        end
      end
    end

    def acknowledge!(actor:, room:, handoff_id:, expected_status:)
      raise Errors::Unauthorized unless Rails.env.production? &&
        actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
      raise Errors::InvalidSelection unless handoff_id.instance_of?(Integer) &&
        handoff_id.positive? && expected_status == "pending"

      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          raise Errors::Unauthorized unless current&.direct_message?
          scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          User.lock("FOR NO KEY UPDATE").find(actor.id)
          handoff = AiDialogueLiveOperatorHandoff.where(room_id: current.id, owner_id: actor.id)
            .lock.find_by(id: handoff_id)
          raise Errors::InvalidSelection unless handoff
          raise Conflict unless handoff.status == expected_status &&
            !DialogueSimulationJournal.new.closed_live_operator_handoff_at(handoff, scope: scope)
          if current?(handoff, current, actor)
            handoff.update!(status: "acknowledged", acknowledged_at: Time.current)
          else
            mark_stale!(handoff)
          end
          snapshot(handoff)
        end
      end
    end

    def close!(actor:, room:, handoff_id:, expected_status:, confirmed:)
      handoff, closed_at = DialogueSimulationJournal.new.close_live_operator_handoff!(
        actor: actor, room: room, handoff_id: handoff_id, expected_status: expected_status,
        confirmed: confirmed)
      snapshot(handoff, closed_at: closed_at)
    rescue DialogueSimulationJournal::Conflict
      raise Conflict
    end

    private

    def current?(handoff, room, actor)
      run = AiDialogueSimulation.find_by(id: handoff.ai_dialogue_simulation_id,
        ai_dialogue_policy_revision_id: handoff.ai_dialogue_policy_revision_id)
      return false unless run && run.source_message_id == handoff.source_message_id &&
        run.activation_event_id.present?
      policy = run.ai_dialogue_policy_revision
      return false unless policy.pilot_live? && policy.user_id == actor.id &&
        policy.room_id == room.id && policy.revision == handoff.policy_revision &&
        AiDialoguePolicyRevision.where(room_id: room.id, user_id: actor.id)
          .order(revision: :desc).pick(:id) == policy.id
      source = room.messages.lock.find_by(id: handoff.source_message_id, user_id: policy.peer_id)
      return false unless source && source.updated_at.utc.iso8601(6) == run.source_version
      hold = AiUsageReservation.lock.find_by(id: handoff.ai_usage_reservation_id,
        dialogue_simulation_id: run.id, room_id: room.id, user_id: actor.id)
      return false unless hold && hold.state == "settled" &&
        hold.live_response_origin == "http_observed" &&
        hold.live_response_retention == "enabled" &&
        hold.live_dispatch_request_hmac == handoff.request_hmac &&
        hold.live_structured_response_hmac == handoff.response_hmac &&
        DialoguePaidRequestBinding.live_response_observation_integrity_valid?(hold)
      grant = DialogueLivePaidGrant.new.observe(actor: actor, room: room)
      raise Unavailable if grant[:status] == :unavailable
      return false unless grant[:status] == :current &&
        grant[:event_id] == hold.live_paid_grant_event_id
      activation = DialoguePolicyStore.new.observe_pilot_intake_activation(actor: actor, room: room)
      raise Unavailable if activation.reason == :configuration_unavailable ||
        activation.reason == :runtime_unavailable
      activation.status == :armed && activation.activation_event_id == run.activation_event_id
    end

    def mark_stale!(handoff)
      handoff.update!(status: "stale", acknowledged_at: Time.current)
    end

    def snapshot(handoff, closed_at: nil)
      item = {id: handoff.id, status: closed_at ? "closed" : handoff.status, reason: handoff.reason,
        source_message_id: handoff.source_message_id, policy_revision: handoff.policy_revision,
        created_at: handoff.created_at.utc.iso8601(6),
        acknowledged_at: handoff.acknowledged_at&.utc&.iso8601(6),
        paid_authorized: false, send_authorized: false}
      item[:closed_at] = closed_at.utc.iso8601(6) if closed_at
      item.freeze
    end
  end
end
