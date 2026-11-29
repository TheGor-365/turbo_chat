# frozen_string_literal: true

require "json"
require "openssl"

module AiWorkspace
  # H3c: explicit, own-draft-only, development-only paid call gate.
  # This does not permit room history, automatic correction or production use.
  class ManualDraftGeneration
    Result = Struct.new(:text, :model, :cost_ticks, keyword_init: true)

    def self.enabled?
      Rails.env.development? && ENV["XAI_DRAFT_GENERATION_ENABLED"] == "1" &&
        ENV["XAI_API_KEY"].to_s.start_with?("xai-")
    end

    def initialize(ledger: LocalBudgetLedger.new, preflight: OwnDraftPreflight.new,
      provider_factory: ->(key) { Providers::XaiResponses.new(api_key: key) })
      @ledger = ledger
      @preflight = preflight
      @provider_factory = provider_factory
    end

    def call(actor:, room:, draft_text:, preset_id:, request_id:, confirmed:, target_locale: nil,
      writing_language: nil, writing_tone: nil)
      raise Errors::ProviderUnavailable, "AI generation is disabled." unless self.class.enabled?
      raise Errors::ConsentRequired, "Confirm this single external request." unless confirmed == "1"
      personal_revision = PersonalEnablement.authorize!(actor: actor).revision
      prepared = @preflight.prepare(actor: actor, room: room, draft_text: draft_text,
        preset_id: preset_id, target_locale: target_locale, approved_preview: true,
        writing_language: writing_language, writing_tone: writing_tone)
      raise Errors::InvalidSelection, "Remove sensitive data from this draft." unless prepared.rows.first.warnings.empty?

      PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
      # Keyed fingerprint: never persist the draft or an unkeyed text hash.
      fingerprint = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base,
        JSON.generate(["own_draft", room.id, prepared.rows.first.text, prepared.preset_snapshot,
          prepared.target_locale, prepared.writing_language, prepared.writing_tone]))
      reservation = @ledger.reserve!(actor_id: actor.id, request_id: request_id,
        operation_fingerprint: fingerprint)
      # Always recheck current membership immediately before dispatch. The
      # single-host local ledger is not sufficient for production revocation
      # semantics and is intentionally not enabled beyond development.
      begin
        room.reload
        raise Errors::Unauthorized, "Conversation unavailable." unless room.accessible_to?(actor)
        PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
      rescue Errors::ConsentRequired, Errors::InvalidSelection, Errors::Unauthorized
        @ledger.settle!(reservation: reservation, cost_ticks: 0)
        raise
      end
      provider = @provider_factory.call(ENV.fetch("XAI_API_KEY"))
      output = provider.generate!(prepared)
      @ledger.settle!(reservation: reservation, cost_ticks: output.cost_in_usd_ticks)
      PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
      Result.new(text: output.text, model: output.model,
        cost_ticks: output.cost_in_usd_ticks).freeze
    rescue Providers::XaiResponses::ProviderUnavailable
      # Unknown billing outcome: hold the reserved $0.10 conservatively.
      raise Errors::ProviderUnavailable, "AI generation unavailable."
    end
  end
end
