# frozen_string_literal: true

require "json"
require "openssl"

module AiWorkspace
  # Explicit development or restricted production pilot paid call gate. Contextual edits require
  # separate activation, an approved snapshot and current author grants.
  class ManualDraftGeneration
    Result = Struct.new(:text, :model, :cost_ticks, :source_ids, :context_receipt, :generation_details, keyword_init: true)

    def self.enabled?
      (Rails.env.development? || ProductionPilot.enabled?) && ENV["XAI_DRAFT_GENERATION_ENABLED"] == "1" &&
        ENV["XAI_API_KEY"].to_s.start_with?("xai-")
    end

    def self.contextual_enabled?
      enabled? && ENV["XAI_CONTEXTUAL_DRAFT_ENABLED"] == "1"
    end

    def initialize(contextual_preflight: ContextualDraftPreflight.new, ledger: PostgresUsageLedger.new, preflight: OwnDraftPreflight.new,
      provider_factory: ->(key) { Providers::XaiResponses.new(api_key: key) })
      @contextual_preflight = contextual_preflight
      @ledger = ledger
      @preflight = preflight
      @provider_factory = provider_factory
    end

    def call(actor:, room:, draft_text:, preset_id:, request_id:, confirmed:, target_locale: nil,
      writing_language: nil, writing_tone: nil, context_snapshot: nil, prepared_review_token: nil)
      raise Errors::ProviderUnavailable, "AI generation is disabled." unless self.class.enabled?
      raise Errors::Unauthorized if GuestVisit.guest_room?(room)
      ProductionPilot.authorize!(actor: actor)
      raise Errors::Unauthorized, "Durable budget required." if Rails.env.production? && !@ledger.is_a?(PostgresUsageLedger)
      raise Errors::ConsentRequired, "Confirm this single external request." unless confirmed == "1"
      personal_revision = PersonalEnablement.authorize!(actor: actor).revision
      prepared = @preflight.prepare(actor: actor, room: room, draft_text: draft_text,
        preset_id: preset_id, target_locale: target_locale, approved_preview: true,
        writing_language: writing_language, writing_tone: writing_tone)
      raise Errors::InvalidSelection, "Remove sensitive data from this draft." unless prepared.rows.first.warnings.empty?

      if context_snapshot
        raise Errors::ProviderUnavailable, "Contextual draft editing is disabled." unless self.class.contextual_enabled?
        @contextual_preflight.revalidate!(snapshot: context_snapshot, actor: actor, room: room, prepared: prepared)
        raise Errors::InvalidSelection, "No relevant authorized context." unless context_snapshot.input
        context_receipt = ContextualDraftReceipt.capture!(actor: actor, room: room,
          source_ids: context_snapshot.bundle.source_ids, knowledge_receipt: context_snapshot.knowledge&.receipt,
          instruction_revision: context_snapshot.room_instruction&.revision_number)
        @contextual_preflight.revalidate!(snapshot: context_snapshot, actor: actor, room: room, prepared: prepared)
      end
      PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
      # Every explicit draft operation must present the server-issued review.
      # Keep the gate here as well as at HTTP ingress: internal callers may
      # not bypass it. Consent, context selection and budget remain separate.
      verify_review = lambda do
        if context_snapshot
          PreparedSpendReview.verify_contextual_draft!(token: prepared_review_token,
            actor: actor, room: room, prepared: prepared, snapshot: context_snapshot,
            request_id: request_id, personal_revision: personal_revision)
        else
          PreparedSpendReview.verify_own_draft!(token: prepared_review_token,
            actor: actor, room: room, prepared: prepared, request_id: request_id,
            personal_revision: personal_revision)
        end
      end
      verify_review.call
      # Keyed fingerprint: never persist the draft or an unkeyed text hash.
      fingerprint = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base,
        JSON.generate(["own_draft", room.id, prepared.rows.first.text, prepared.preset_snapshot,
          prepared.target_locale, prepared.writing_language, prepared.writing_tone,
          context_snapshot&.input, context_snapshot&.grant_fingerprint,
          context_snapshot&.selected_ids] +
          (context_snapshot&.knowledge ? [context_snapshot.knowledge.receipt] : []) +
          (context_snapshot&.room_instruction ? [[context_snapshot.room_instruction.revision_number,
            context_snapshot.room_instruction.sha256]] : [])))
      durable = @ledger.is_a?(PostgresUsageLedger)
      reservation = if durable
        @ledger.reserve!(actor: actor, room: room, request_id: request_id,
          purpose: prepared.operation == "translate" ? "translation" : "beautify",
          operation_fingerprint: fingerprint)
      else
        @ledger.reserve!(actor_id: actor.id, request_id: request_id, operation_fingerprint: fingerprint)
      end
      provider_started = false
      # Recheck authorization after the shared budget reservation.
      begin
        room.reload
        raise Errors::Unauthorized, "Conversation unavailable." unless room.accessible_to?(actor)
        PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
        verify_review.call
        if context_snapshot
          @contextual_preflight.revalidate!(snapshot: context_snapshot, actor: actor, room: room, prepared: prepared)
          raise Errors::InvalidSelection, "Context sources changed." unless ContextualDraftReceipt.valid?(
            receipt: context_receipt, actor: actor, room: room)
        end
      rescue Errors::ConsentRequired, Errors::InvalidSelection, Errors::Unauthorized, ActiveRecord::RecordNotFound
        @ledger.settle!(reservation: reservation, cost_ticks: 0)
        raise
      end
      ProductionPilot.authorize!(actor: actor)
      raise Errors::ProviderUnavailable unless self.class.enabled? && (!context_snapshot || self.class.contextual_enabled?)
      provider = @provider_factory.call(ENV.fetch("XAI_API_KEY"))
      provider_started = true
      output = if context_snapshot
        provider.generate_contextual_draft!(prepared, bundle: context_snapshot.bundle,
          room_id: room.id, actor_id: actor.id,
          **(context_snapshot.knowledge ? { knowledge: context_snapshot.knowledge } : {}),
          **(context_snapshot.room_instruction ? { room_instruction: context_snapshot.room_instruction } : {}))
      else
        provider.generate!(prepared)
      end
      @ledger.settle!(reservation: reservation, cost_ticks: output.cost_in_usd_ticks)
      # Reference history must not introduce new commercial commitments into an edit.
      ReplyOutputGuard.validate!(text: output.text, bundle: prepared, hint: "") if context_snapshot
      PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
      if context_snapshot
        @contextual_preflight.revalidate!(snapshot: context_snapshot, actor: actor, room: room, prepared: prepared)
        raise Errors::InvalidSelection, "Context sources changed." unless ContextualDraftReceipt.valid?(
          receipt: context_receipt, actor: actor, room: room)
      end
      Result.new(text: output.text, model: output.model,
        cost_ticks: output.cost_in_usd_ticks,
        source_ids: (context_snapshot ? context_snapshot.bundle.source_ids : [].freeze),
        context_receipt: context_receipt,
        generation_details: {
          version: 1, mode: context_snapshot ? "contextual_draft" : "own_draft",
          preset_id: prepared.preset_snapshot.fetch("id"),
          operation: prepared.operation,
          writing_language: prepared.writing_language,
          writing_tone: prepared.writing_tone,
          target_locale: prepared.target_locale,
          model: output.model,
          input_tokens: output.input_tokens,
          output_tokens: output.output_tokens,
          cost_ticks: output.cost_in_usd_ticks,
          source_count: context_snapshot ? context_snapshot.bundle.source_ids.size : 0,
          source_refs: (context_snapshot ? context_snapshot.bundle.source_ids.map { |id| "M#{id}".freeze } : []).freeze,
          request_metadata: output.request_metadata
        }.merge(context_snapshot&.knowledge ? {
          knowledge_refs: context_snapshot.knowledge.rows.map(&:ref).freeze
        } : {}).merge(context_snapshot&.room_instruction ? {
          instruction_revision: context_snapshot.room_instruction.revision_number
        } : {}).freeze).freeze
    rescue Providers::XaiResponses::ProviderUnavailable => error
      if Rails.env.development? && reservation
        reasons = %w[http_error response_size invalid_json connect_timeout read_timeout tls_error
          dns_error transport_error invalid_envelope response_not_completed model_mismatch
          invalid_output invalid_usage unknown]
        reason = reasons.include?(error.reason) ? error.reason : "unknown"
        status = error.http_status
        Rails.logger.warn({ event: "ai_draft_provider_failure", reservation_id: durable ? reservation.id : nil,
          reason: reason, provider_http_status: status.is_a?(Integer) && status.between?(100, 599) ? status : nil,
          provider_started: provider_started == true,
          request_not_sent: error.request_not_sent? }.to_json)
      end
      # Only the native transport's proven pre-dispatch timeout can settle
      # the NEW reservation at zero. Never infer this from a reason string,
      # and never reconcile historical uncertain reservations here.
      if durable && reservation && error.request_not_sent? &&
          AiUsageReservation.where(id: reservation.id).pick(:state) == "reserved"
        @ledger.settle!(reservation: reservation, cost_ticks: 0)
      end
      # Unknown billing outcome: hold the reserved $0.10 conservatively.
      raise Errors::ProviderUnavailable, "AI generation unavailable."
    ensure
      if durable && reservation && AiUsageReservation.where(id: reservation.id).pick(:state) == "reserved"
        if provider_started
          @ledger.mark_uncertain!(reservation: reservation)
        else
          @ledger.settle!(reservation: reservation, cost_ticks: 0)
        end
      end
    end
  end
end
