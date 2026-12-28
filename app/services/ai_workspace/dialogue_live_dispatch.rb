# frozen_string_literal: true

module AiWorkspace
  # P1-B2a same-process dispatch boundary. The single caller that records
  # a new intent may proceed; persisted intents are never resume handles.
  # The explicit bounded worker may call this; no controller or schedule
  # does. Actual admission remains closed until quote/account/privacy
  # proof. Accounting only, no Send.
  class DialogueLiveDispatch
    ENV_KEY = "DIALOGUE_LIVE_PILOT_DISPATCH"

    def run!(actor:, room:, expected_request_hmac:, confirmed:)
      committed = transport_entered = response_observed = receipt_recorded = false
      raise Errors::Unauthorized unless enabled? && confirmed.equal?(true) &&
        actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
      raise Errors::InvalidSelection unless expected_request_hmac.instance_of?(String) &&
        DialoguePaidRequestBinding::SHA.match?(expected_request_hmac)
      # A nested transaction/savepoint could return a marker which later
      # rolls back. Do not permit network from such a transaction.
      require_committed_boundary!
      observer = DialogueEvidenceObservation.new
      prepared = observer.prepare_next_live_request!(actor: actor, room: room)
      invalid! unless prepared && ActiveSupport::SecurityUtils.secure_compare(
        prepared.binding.fetch(:request_hmac), expected_request_hmac)
      admission = DialogueLiveDispatchAdmission.new
      invalid! unless admission.verify!(prepared: prepared).equal?(true)
      key = exact_current_key!(prepared)

      # Exact expected digest must still match INSIDE the ledger write.
      # The winner gets only a metadata receipt; a competing call loses.
      marker = PostgresUsageLedger.new.record_live_pilot_dispatch_intent!(actor: actor, room: room,
        confirmed: true, expected_request_hmac: expected_request_hmac)
      committed = true
      invalid! unless marker[:status] == :live_intent_recorded &&
        marker[:reservation_id] == prepared.metadata.fetch(:reservation_id)
      require_committed_boundary!

      # Re-derive permission/dependencies/hold/wire after COMMIT. Neither a
      # lost process nor any API receiving a persisted marker can reach here.
      fresh = observer.prepare_next_live_request!(actor: actor, room: room, intent: true)
      invalid! unless enabled? && same_request?(prepared, fresh)
      invalid! unless admission.verify!(prepared: fresh).equal?(true)
      invalid! unless exact_current_key!(fresh) == key
      require_committed_boundary!
      invalid! unless enabled?
      transport_entered = true
      result = Providers::XaiResponses.new(api_key: key).generate_live_dialogue_wire!(fresh)
      response_observed = true
      # Persist bounded accounting evidence before any current-permission
      # recheck. Failure here leaves the full committed uncertain hold;
      # no result is delivered, settlement or retry authorized.
      response = PostgresUsageLedger.new.record_live_pilot_response_observation!(prepared: fresh, result: result)
      receipt_recorded = response.fetch(:receipt_recorded)

      # The observer requires an uncertain hold. Recheck before settlement,
      # but never let loss of delivery permission erase an observed expense.
      begin
        current = observer.prepare_next_live_request!(actor: actor, room: room, intent: true) if enabled?
      ensure
        accounting = PostgresUsageLedger.new.settle_live_pilot_response!(prepared: fresh,
          expected_receipt_hmac: response.fetch(:receipt_hmac))
      end
      unless enabled? && same_request?(fresh, current) && response[:status] == :structure_observed &&
          response[:response_retention] == "enabled" && accounting[:status] == :settled && !accounting[:overage] && !accounting[:already_settled]
        return outcome(:quarantined, transport_entered, response_observed, receipt_recorded: receipt_recorded)
      end
      review = DialogueStructuredOutput.new.review_live!(prepared: current, response: result,
        expected_response_hmac: response.fetch(:response_hmac))
      if review.status == :handoff
        handoff = DialogueLiveOperatorHandoffStore.new.record!(actor: actor, room: room,
          prepared: current, response_hmac: response.fetch(:response_hmac), reason: review.reason)
        return outcome(:handoff, transport_entered, response_observed,
          receipt_recorded: receipt_recorded, handoff_id: handoff.fetch(:id),
          handoff_status: :pending, reason: review.reason)
      end
      if review.status == :faq_planned
        proposal = DialogueLiveOwnerProposalStore.new.record!(actor: actor, room: room,
          prepared: current, response_hmac: response.fetch(:response_hmac))
        return outcome(:faq_planned, transport_entered, response_observed,
          receipt_recorded: receipt_recorded, faq_hmac: current.faq_hmac,
          owner_proposal_id: proposal.fetch(:id), owner_review_status: :pending,
          request_hmac: response.fetch(:request_hmac), response_hmac: response.fetch(:response_hmac))
      end
      invalid! unless review.status == :ask_planned
      outcome(:ask_planned, transport_entered, response_observed,
        receipt_recorded: receipt_recorded, step_id: review.step_id, fact_id: review.fact_id,
        request_hmac: response.fetch(:request_hmac), response_hmac: response.fetch(:response_hmac),
        reported_input_tokens: response.fetch(:reported_input_tokens),
        reported_output_tokens: response.fetch(:reported_output_tokens),
        reported_cost_ticks: response.fetch(:reported_cost_ticks))
    rescue DialogueLiveDispatchAdmission::Blocked => error
      return outcome(:blocked, false, false, missing: error.missing) unless committed
      outcome(:quarantined, transport_entered, response_observed, receipt_recorded: receipt_recorded)
    rescue Errors::Unauthorized, Errors::InvalidSelection, Errors::ConsentRequired, Errors::BudgetExceeded,
        ActiveRecord::RecordNotFound, ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid,
        Providers::XaiResponses::ProviderUnavailable, XaiAccountProfileVerifier::VerificationFailed
      raise unless committed
      outcome(:quarantined, transport_entered, response_observed, receipt_recorded: receipt_recorded)
    end

    private

    def enabled?
      Rails.env.production? && ENV[ENV_KEY] == "1" && ENV[PostgresUsageLedger::LIVE_INTENT_ENV] == "1"
    end

    def require_committed_boundary!
      db = ActiveRecord::Base.connection
      invalid! unless db.adapter_name == "PostgreSQL" && !db.transaction_open? &&
        db.select_value("SELECT pg_is_in_recovery()") == false &&
        AiUsageReservation::LIVE_RESPONSE_COLUMNS.all? { |column| db.column_exists?(:ai_usage_reservations, column) }
    end

    def same_request?(before, after)
      after && before.metadata == after.metadata && before.scope == after.scope && before.body == after.body &&
        before.faq_hmac == after.faq_hmac && before.faq_match == after.faq_match && before.source_message_id == after.source_message_id && before.script.sha256 == after.script.sha256
    end

    def exact_current_key!(prepared)
      key = ENV["XAI_API_KEY"].to_s
      fingerprint = XaiAccountProfileVerifier.credential_fingerprint(key)
      profile = DialogueProviderProfileStore.new.observe_current
      invalid! unless profile[:status] == :verified &&
        profile[:profile_fingerprint] == prepared.scope.fetch(:provider_profile_fingerprint)
      row = AiDialogueProviderProfile.find_by(id: profile[:profile_id], verification_origin: "live_api",
        profile_fingerprint: profile[:profile_fingerprint], credential_fingerprint: fingerprint)
      invalid! unless row&.integrity_valid? && row.expires_at > Time.current
      key.dup.freeze
    end

    def invalid!
      raise Errors::InvalidSelection, "Live Dialogue dispatch unavailable or changed."
    end

    def outcome(status, entered, observed, **metadata)
      {status: status, transport_entered: entered, response_observed: observed, receipt_recorded: false,
        provider_provenance_verified: false, settlement_authorized: false, retry_authorized: false,
        paid_authorized: false, send_authorized: false, result_access_authorized: false}.merge(metadata).freeze
    end
  end
end
