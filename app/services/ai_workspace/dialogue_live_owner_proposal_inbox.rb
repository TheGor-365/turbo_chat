# frozen_string_literal: true

module AiWorkspace
  # Owner-only read model for durable FAQ candidates. Reading revalidates every
  # dependency under the canonical room lock; changed candidates become stale.
  # This is not an approval, message, notification, retry or Send capability.
  class DialogueLiveOwnerProposalInbox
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
          DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          User.lock("FOR NO KEY UPDATE").find(actor.id)

          rows = AiDialogueLiveOwnerProposal.where(room_id: current.id, owner_id: actor.id)
            .order(created_at: :desc, id: :desc).limit(LIMIT).lock.to_a
          rows.each { |row| mark_stale!(row) if %w[pending accepted].include?(row.status) && !current?(row, current, actor) }
          rows.map { |row| snapshot(row) }.freeze
        end
      end
    end

    # Explicit owner review is a state transition only. Acceptance does not
    # authorize delivery, message creation, notification or provider work.
    def decide!(actor:, room:, proposal_id:, decision:, expected_status:)
      raise Errors::Unauthorized unless Rails.env.production? &&
        actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
      raise Errors::InvalidSelection unless proposal_id.instance_of?(Integer) && proposal_id.positive? &&
        %w[accept reject].include?(decision) && expected_status == "pending"

      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          raise Errors::Unauthorized unless current&.direct_message?
          DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          User.lock("FOR NO KEY UPDATE").find(actor.id)

          proposal = AiDialogueLiveOwnerProposal.where(room_id: current.id, owner_id: actor.id)
            .lock.find_by(id: proposal_id)
          raise Errors::InvalidSelection unless proposal
          raise Conflict unless proposal.status == expected_status

          if current?(proposal, current, actor)
            proposal.update!(status: decision == "accept" ? "accepted" : "rejected", reviewed_at: Time.current)
          else
            mark_stale!(proposal)
          end
          snapshot(proposal)
        end
      end
    end

    private

    def current?(proposal, room, actor)
      run = AiDialogueSimulation.find_by(id: proposal.ai_dialogue_simulation_id,
        ai_dialogue_policy_revision_id: proposal.ai_dialogue_policy_revision_id)
      return false unless run && run.source_message_id == proposal.source_message_id &&
        run.activation_event_id.present?

      policy = run.ai_dialogue_policy_revision
      return false unless policy.pilot_live? && policy.user_id == actor.id &&
        policy.room_id == room.id && policy.revision == proposal.policy_revision &&
        AiDialoguePolicyRevision.where(room_id: room.id, user_id: actor.id)
          .order(revision: :desc).pick(:id) == policy.id

      source = room.messages.lock.find_by(id: proposal.source_message_id, user_id: policy.peer_id)
      return false unless source && source.updated_at.utc.iso8601(6) == run.source_version

      hold = AiUsageReservation.lock.find_by(id: proposal.ai_usage_reservation_id,
        dialogue_simulation_id: run.id, room_id: room.id, user_id: actor.id)
      return false unless hold && hold.state == "settled" &&
        hold.live_response_origin == "http_observed" &&
        hold.live_response_retention == "enabled" &&
        hold.live_dispatch_request_hmac == proposal.request_hmac &&
        hold.live_structured_response_hmac == proposal.response_hmac &&
        DialoguePaidRequestBinding.live_response_observation_integrity_valid?(hold)

      grant = DialogueLivePaidGrant.new.observe(actor: actor, room: room)
      raise Unavailable if grant[:status] == :unavailable
      return false unless grant[:status] == :current && grant[:event_id] == hold.live_paid_grant_event_id

      activation = DialoguePolicyStore.new.observe_pilot_intake_activation(actor: actor, room: room)
      raise Unavailable if activation.reason == :configuration_unavailable ||
        activation.reason == :runtime_unavailable
      return false unless activation.status == :armed &&
        activation.activation_event_id == run.activation_event_id

      asset = AiKnowledgeAsset.lock.find_by(id: proposal.ai_knowledge_asset_id,
        room_id: room.id, owner_id: actor.id, lock_version: proposal.knowledge_asset_revision)
      return false unless asset&.shared_membership_id.present?

      match = begin
        DialogueLiveFaq.match!(room: room, actor: actor,
          receipt: policy.snapshot.configuration.knowledge_receipt,
          question: source.body, request_hmac: proposal.request_hmac)
      rescue Errors::InvalidSelection, Errors::ConsentRequired
        nil
      end
      match && match.asset_id == proposal.ai_knowledge_asset_id &&
        match.asset_revision == proposal.knowledge_asset_revision &&
        match.hmac == proposal.faq_hmac && match.answer == proposal.candidate_body
    end

    def mark_stale!(proposal)
      proposal.update!(status: "stale", reviewed_at: Time.current)
    end

    def snapshot(proposal)
      {
        id: proposal.id, status: proposal.status,
        candidate_body: proposal.candidate_body,
        source_message_id: proposal.source_message_id,
        policy_revision: proposal.policy_revision,
        knowledge_asset_revision: proposal.knowledge_asset_revision,
        created_at: proposal.created_at.utc.iso8601(6),
        reviewed_at: proposal.reviewed_at&.utc&.iso8601(6),
        paid_authorized: false, send_authorized: false
      }.freeze
    end
  end
end
