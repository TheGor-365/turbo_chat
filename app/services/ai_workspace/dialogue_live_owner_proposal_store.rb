# frozen_string_literal: true

module AiWorkspace
  # Creates one durable, owner-authored FAQ answer candidate after a verified
  # live response has been settled. This is a review inbox record only:
  # no message, notification, approval, provider retry or Send.
  class DialogueLiveOwnerProposalStore
    def record!(actor:, room:, prepared:, response_hmac:)
      raise Errors::Unauthorized unless Rails.env.production? &&
        actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
      invalid! unless prepared.instance_of?(DialogueLiveRequestBinding::Prepared) &&
        prepared.faq_match.instance_of?(DialogueLiveFaq::Match) &&
        prepared.faq_hmac == prepared.faq_match.hmac &&
        response_hmac.instance_of?(String) && DialoguePaidRequestBinding::SHA.match?(response_hmac) &&
        prepared.binding.fetch(:request_hmac).instance_of?(String) &&
        DialoguePaidRequestBinding::SHA.match?(prepared.binding.fetch(:request_hmac))

      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)
          DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          User.lock("FOR NO KEY UPDATE").find(actor.id)

          run_id = prepared.metadata.fetch(:run_id)
          reservation_id = prepared.metadata.fetch(:reservation_id)
          run = AiDialogueSimulation.joins(:ai_dialogue_policy_revision)
            .where(id: run_id, ai_dialogue_policy_revisions: {
              room_id: current.id, user_id: actor.id, publication_origin: "product_setup"
            }).lock.first
          invalid! unless run && run.source_message_id == prepared.source_message_id &&
            run.ai_dialogue_policy_revision.revision == prepared.scope.fetch(:policy_revision) &&
            run.ai_dialogue_policy_revision_id == prepared.scope.fetch(:policy_id)

          policy = run.ai_dialogue_policy_revision
          invalid! unless policy.pilot_live? && policy.revision == prepared.scope.fetch(:policy_revision) &&
            run.activation_event_id == prepared.scope.fetch(:activation_event_id)

          source = current.messages.lock.find_by(id: run.source_message_id, user_id: policy.peer_id)
          invalid! unless source && source.updated_at.utc.iso8601(6) == run.source_version

          grant = DialogueLivePaidGrant.new.observe(actor: actor, room: current)
          activation = DialoguePolicyStore.new.observe_pilot_intake_activation(actor: actor, room: current)
          invalid! unless grant[:status] == :current && grant[:fingerprint] == prepared.scope.fetch(:owner_grant_fingerprint) &&
            activation.status == :armed && activation.activation_event_id == run.activation_event_id

          asset_match = DialogueLiveFaq.match!(room: current, actor: actor,
            receipt: policy.snapshot.configuration.knowledge_receipt,
            question: prepared.faq_match.question, request_hmac: prepared.binding.fetch(:request_hmac))
          invalid! unless asset_match == prepared.faq_match
          asset = AiKnowledgeAsset.lock.find_by(id: asset_match.asset_id,
            room_id: current.id, owner_id: actor.id, lock_version: asset_match.asset_revision)
          invalid! unless asset && asset.shared_membership_id.present?

          hold = AiUsageReservation.lock.find_by(id: reservation_id, dialogue_simulation_id: run.id,
            room_id: current.id, user_id: actor.id, live_paid_grant_event_id: grant[:event_id])
          invalid! unless hold && hold.state == "settled" &&
            hold.live_response_origin == "http_observed" && hold.live_response_retention == "enabled" &&
            hold.live_dispatch_request_hmac == prepared.binding.fetch(:request_hmac) &&
            hold.live_structured_response_hmac == response_hmac &&
            DialoguePaidRequestBinding.live_response_observation_integrity_valid?(hold)

          attrs = {
            room: current, owner: actor, ai_dialogue_simulation: run, ai_usage_reservation: hold,
            ai_knowledge_asset: asset, source_message: source, ai_dialogue_policy_revision: policy,
            policy_revision: policy.revision, knowledge_asset_revision: asset_match.asset_revision,
            request_hmac: prepared.binding.fetch(:request_hmac), response_hmac: response_hmac,
            faq_hmac: asset_match.hmac, candidate_body: asset_match.answer, status: "pending"
          }
          proposal = AiDialogueLiveOwnerProposal.create_or_find_by!(ai_dialogue_simulation_id: run.id) do |row|
            attrs.each { |key, value| row.public_send("#{key}=", value) }
          end
          invalid! unless same_proposal?(proposal, attrs)
          snapshot(proposal)
        end
      end
    rescue ActiveRecord::RecordNotUnique
      raise Errors::InvalidSelection, "Owner proposal already recorded."
    end

    private

    def same_proposal?(proposal, attrs)
      attrs.all? do |key, value|
        actual = proposal.public_send(key)
        key == :candidate_body ? actual == value : actual == value
      end
    end

    def snapshot(proposal)
      {id: proposal.id, status: proposal.status.to_sym, room_id: proposal.room_id,
        source_message_id: proposal.source_message_id, policy_revision: proposal.policy_revision,
        knowledge_asset_id: proposal.ai_knowledge_asset_id,
        knowledge_asset_revision: proposal.knowledge_asset_revision,
        candidate_body: proposal.candidate_body.dup.freeze,
        request_hmac: proposal.request_hmac, response_hmac: proposal.response_hmac,
        faq_hmac: proposal.faq_hmac, paid_authorized: false, send_authorized: false}.freeze
    end

    def invalid!
      raise Errors::InvalidSelection, "Live owner proposal unavailable or changed."
    end
  end
end
