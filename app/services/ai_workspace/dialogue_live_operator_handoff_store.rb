# frozen_string_literal: true

module AiWorkspace
  # Persists a bounded operator handoff only after verified response retention
  # and exact ledger settlement. Never stores provider text or grants Send.
  class DialogueLiveOperatorHandoffStore
    def record!(actor:, room:, prepared:, response_hmac:, reason:)
      raise Errors::Unauthorized unless Rails.env.production? &&
        actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
      invalid! unless prepared.instance_of?(DialogueLiveRequestBinding::Prepared) &&
        reason.is_a?(Symbol) && AiDialogueLiveOperatorHandoff::REASONS.include?(reason.to_s) &&
        response_hmac.instance_of?(String) && DialoguePaidRequestBinding::SHA.match?(response_hmac) &&
        prepared.binding.fetch(:request_hmac).instance_of?(String) &&
        DialoguePaidRequestBinding::SHA.match?(prepared.binding.fetch(:request_hmac))

      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)
          DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          User.lock("FOR NO KEY UPDATE").find(actor.id)

          run = AiDialogueSimulation.joins(:ai_dialogue_policy_revision)
            .where(id: prepared.metadata.fetch(:run_id), ai_dialogue_policy_revisions: {
              room_id: current.id, user_id: actor.id, publication_origin: "product_setup"
            }).lock.first
          invalid! unless run && run.source_message_id == prepared.source_message_id &&
            run.ai_dialogue_policy_revision_id == prepared.scope.fetch(:policy_id) &&
            run.ai_dialogue_policy_revision.revision == prepared.scope.fetch(:policy_revision) &&
            run.activation_event_id == prepared.scope.fetch(:activation_event_id)

          policy = run.ai_dialogue_policy_revision
          invalid! unless policy.pilot_live?
          source = current.messages.lock.find_by(id: run.source_message_id, user_id: policy.peer_id)
          invalid! unless source && source.updated_at.utc.iso8601(6) == run.source_version

          grant = DialogueLivePaidGrant.new.observe(actor: actor, room: current)
          activation = DialoguePolicyStore.new.observe_pilot_intake_activation(actor: actor, room: current)
          invalid! unless grant[:status] == :current &&
            grant[:fingerprint] == prepared.scope.fetch(:owner_grant_fingerprint) &&
            activation.status == :armed && activation.activation_event_id == run.activation_event_id

          hold = AiUsageReservation.lock.find_by(id: prepared.metadata.fetch(:reservation_id),
            dialogue_simulation_id: run.id, room_id: current.id, user_id: actor.id,
            live_paid_grant_event_id: grant[:event_id])
          invalid! unless hold && hold.state == "settled" &&
            hold.live_response_origin == "http_observed" &&
            hold.live_response_retention == "enabled" &&
            hold.live_dispatch_request_hmac == prepared.binding.fetch(:request_hmac) &&
            hold.live_structured_response_hmac == response_hmac &&
            DialoguePaidRequestBinding.live_response_observation_integrity_valid?(hold)

          attrs = {
            room: current, owner: actor, ai_dialogue_simulation: run,
            ai_usage_reservation: hold, source_message_id: source.id,
            ai_dialogue_policy_revision: policy, policy_revision: policy.revision,
            reason: reason.to_s, request_hmac: prepared.binding.fetch(:request_hmac),
            response_hmac: response_hmac, status: "pending"
          }
          handoff = AiDialogueLiveOperatorHandoff.create_or_find_by!(ai_dialogue_simulation_id: run.id) do |row|
            attrs.each { |key, value| row.public_send("#{key}=", value) }
          end
          invalid! unless attrs.all? { |key, value| handoff.public_send(key) == value }
          snapshot(handoff)
        end
      end
    rescue ActiveRecord::RecordNotUnique
      raise Errors::InvalidSelection, "Operator handoff already recorded."
    end

    private

    def snapshot(handoff)
      {id: handoff.id, status: handoff.status.to_sym, reason: handoff.reason.to_sym,
        source_message_id: handoff.source_message_id, policy_revision: handoff.policy_revision,
        created_at: handoff.created_at.utc.iso8601(6), paid_authorized: false,
        send_authorized: false}.freeze
    end

    def invalid!
      raise Errors::InvalidSelection, "Live operator handoff unavailable or changed."
    end
  end
end
