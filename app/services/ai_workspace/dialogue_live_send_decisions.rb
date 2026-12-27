# frozen_string_literal: true

require "json"
require "openssl"

module AiWorkspace
  # Independent, explicit owner decision for one exact settled pilot FAQ.
  # No browser/worker caller, message, journal transition, notification or
  # network access. A future atomic writer must re-observe under its own
  # room/dependency/ledger transaction; this snapshot cannot execute Send.
  class DialogueLiveSendDecisions
    ENV_KEY = "DIALOGUE_LIVE_PILOT_SEND"
    Conflict = DialogueLiveOwnerProposalInbox::Conflict

    def grant!(actor:, room:, proposal_id:, expected_delivery_hmac:, confirmed:)
      invalid! unless confirmed.equal?(true) && positive?(proposal_id) && digest?(expected_delivery_hmac)
      with_room(actor, room) do |current|
        check_enabled!
        prepared = prepare!(actor, current, proposal_id)
        invalid! unless secure_match?(prepared.fetch(:delivery_hmac), expected_delivery_hmac)
        proposal = exact_proposal!(actor, current, proposal_id)
        raise Conflict if decisions(proposal).exists?

        decision = record!(proposal, granted: true, delivery_hmac: prepared.fetch(:delivery_hmac))
        # Re-read live dependencies before the outer commit. Neither
        # this flag nor the decision legally authorizes provider access.
        check_enabled!
        raise Conflict unless prepare!(actor, current, proposal_id) == prepared
        snapshot(:recorded, decision)
      end
    rescue ActiveRecord::RecordNotUnique
      raise Conflict
    end

    # The historical owner can withdraw this exact decision even if scope,
    # current policy, provider profile or the Send switch has been removed.
    # A revoked proposal cannot be re-granted.
    def revoke!(actor:, room:, proposal_id:, expected_decision_id:, confirmed:)
      invalid! unless confirmed.equal?(true) && positive?(proposal_id) && positive?(expected_decision_id)
      with_room(actor, room) do |current|
        proposal = exact_proposal!(actor, current, proposal_id)
        decision = decisions(proposal).lock.find_by(id: expected_decision_id, granted: true)
        raise Conflict unless decision && integrity?(decision, proposal) &&
          !decisions(proposal).where(granted: false).exists?
        revoked = record!(proposal, granted: false, delivery_hmac: decision.delivery_hmac,
          previous_decision_id: decision.id)
        snapshot(:revoked, revoked)
      end
    rescue ActiveRecord::RecordNotUnique
      raise Conflict
    end

    # Internal re-observation only. The caller cannot choose a different
    # source, accepted proposal, grant or FIFO head, or revive a revoked
    # decision. Re-preparation rechecks current paid grant expiry and scope.
    def observe!(actor:, room:, proposal_id:, expected_decision_id:)
      invalid! unless positive?(proposal_id) && positive?(expected_decision_id)
      with_room(actor, room) do |current|
        check_enabled!
        prepared = prepare!(actor, current, proposal_id)
        proposal = exact_proposal!(actor, current, proposal_id)
        decision = decisions(proposal).lock.find_by(id: expected_decision_id, granted: true)
        invalid! unless decision && integrity?(decision, proposal) &&
          decision.decided_at >= proposal.reviewed_at &&
          decision.decided_at <= Time.current &&
          !decisions(proposal).where(granted: false).exists? &&
          secure_match?(decision.delivery_hmac, prepared.fetch(:delivery_hmac))
        check_enabled!
        snapshot(:current, decision)
      end
    end

    private

    def with_room(actor, room)
      raise Errors::Unauthorized unless Rails.env.production? &&
        actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          raise Errors::Unauthorized unless current&.direct_message? &&
            User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          yield current
        end
      end
    end

    def check_enabled!
      raise Errors::Unauthorized unless ENV[ENV_KEY] == "1"
    end

    def prepare!(actor, room, proposal_id)
      DialogueLiveOwnerProposalInbox.new.prepare_delivery!(actor: actor, room: room, proposal_id: proposal_id)
    end

    def exact_proposal!(actor, room, proposal_id)
      AiDialogueLiveOwnerProposal.where(room_id: room.id, owner_id: actor.id)
        .lock.find_by(id: proposal_id) || raise(Errors::Unauthorized)
    end

    def decisions(proposal)
      AiDialogueLiveSendDecision.where(ai_dialogue_live_owner_proposal_id: proposal.id)
    end

    def record!(proposal, granted:, delivery_hmac:, previous_decision_id: nil)
      time = Time.current.utc
      row = AiDialogueLiveSendDecision.create!(ai_dialogue_live_owner_proposal: proposal,
        granted: granted, delivery_hmac: delivery_hmac, previous_decision_id: previous_decision_id,
        decided_at: time, decision_hmac: signature(proposal, granted, delivery_hmac, previous_decision_id, time))
      raise Conflict unless integrity?(row.reload, proposal)
      row
    end

    def signature(proposal, granted, delivery_hmac, previous_decision_id, time)
      identity = ["dialogue-live-send-decision-v1", proposal.id, proposal.owner_id, proposal.room_id,
        granted, previous_decision_id, delivery_hmac, time.utc.iso8601(6)]
      key = Rails.application.key_generator.generate_key("ai-dialogue-live-send-decision-v1", 32)
      OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(identity))
    end

    def integrity?(decision, proposal)
      digest?(decision.delivery_hmac) && digest?(decision.decision_hmac) &&
        decision.decided_at.present? && secure_match?(decision.decision_hmac,
          signature(proposal, decision.granted, decision.delivery_hmac,
            decision.previous_decision_id, decision.decided_at))
    end

    def secure_match?(left, right)
      digest?(left) && digest?(right) && ActiveSupport::SecurityUtils.secure_compare(left, right)
    end

    def digest?(value)
      value.instance_of?(String) && DialoguePaidRequestBinding::SHA.match?(value)
    end

    def positive?(value)
      value.instance_of?(Integer) && value.between?(1, DialoguePaidRequestBinding::MAX_ID)
    end

    def snapshot(status, row)
      {status: status, decision_id: row.id, paid_authorized: false,
        send_authorized: false, retry_authorized: false}.freeze
    end

    def invalid!
      raise Errors::InvalidSelection, "Invalid live pilot Send decision."
    end
  end
end
