# frozen_string_literal: true

require "digest"

module AiWorkspace
  # A short-lived attestation that an authenticated user received a real
  # own-draft xAI result in this room. It is NOT a signature on final authored
  # text: after Beautify the user may edit the suggestion before sending it.
  # No consent to room history and no automatic Send are conferred.
  class DraftProvenance
    PURPOSE = "ai-message-provenance-v1"
    TTL = 30.minutes

    def self.issue(actor:, room:, source_text:, answer_context: nil, draft_context: nil, workflow: nil)
      raise ArgumentError, "Invalid source" unless valid_text?(source_text)
      payload = {
        "v" => 1, "user" => actor.id, "room" => room.id,
        "sha256" => Digest::SHA256.hexdigest(canonical_source(source_text))
      }
      if answer_context
        raise ArgumentError, "Invalid AI answer provenance scope" unless valid_answer_context?(answer_context)
        payload["answer_context"] = answer_context
      end
      if draft_context
        raise ArgumentError, "Invalid contextual draft scope" unless workflow == "contextual_draft_edit" &&
          ContextualDraftReceipt.valid_shape?(draft_context) && !answer_context
        payload["draft_context"] = draft_context
      end
      if workflow
        payload["v"] = 2
        payload["workflow"] = workflow
        raise ArgumentError, "Invalid workflow scope" unless valid_workflow?(payload)
      end
      verifier.generate(payload, expires_in: TTL, purpose: PURPOSE)
    end

    # Return classification only after signature, actor/room, source and
    # contextual reauthorization checks. Old Answer proofs remain ambiguous.
    def self.verified_workflow(token:, actor:, room:, source_text:)
      return nil unless valid?(token: token, actor: actor, room: room, source_text: source_text)
      payload = verifier.verified(token, purpose: PURPOSE)
      return nil unless payload.is_a?(Hash)
      return payload["workflow"] if payload["v"] == 2 && valid_workflow?(payload)
      return nil unless payload["v"] == 1

      payload.key?("answer_context") ? "answer_unclassified" : "own_draft_edit"
    rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError, TypeError
      nil
    end

    def self.valid_workflow?(payload)
      case payload["workflow"]
      when "own_draft_edit"
        !payload.key?("answer_context") && !payload.key?("draft_context")
      when "contextual_draft_edit"
        !payload.key?("answer_context") && ContextualDraftReceipt.valid_shape?(payload["draft_context"])
      when "model_answer", "synthetic_answer"
        !payload.key?("draft_context") && valid_answer_context?(payload["answer_context"])
      else
        false
      end
    end
    private_class_method :valid_workflow?

    def self.valid?(token:, actor:, room:, source_text:)
      return false unless token.is_a?(String) && token.bytesize.between?(20, 12_000)
      return false unless valid_text?(source_text)
      payload = verifier.verified(token, purpose: PURPOSE)
      return false unless payload.is_a?(Hash) && [1, 2].include?(payload["v"])
      return false if payload["v"] == 2 && !valid_workflow?(payload)
      return false unless payload["user"] == actor.id && payload["room"] == room.id
      digest = Digest::SHA256.hexdigest(canonical_source(source_text))
      stored = payload["sha256"]
      return false unless stored.is_a?(String) && stored.bytesize == digest.bytesize &&
        ActiveSupport::SecurityUtils.secure_compare(stored, digest)
      if payload.key?("draft_context")
        return false unless payload["v"] == 2 && payload["workflow"] == "contextual_draft_edit"
        return ContextualDraftReceipt.valid?(receipt: payload["draft_context"], actor: actor, room: room)
      end
      return true unless payload.key?("answer_context")
      # Unlike own-draft Beautify, a contextual answer requires re-checking
      # the exact purpose, current members' grants, source texts and settings
      # at Send time; a once-valid signed suggestion is not perpetual access.
      context = payload["answer_context"]
      return false unless valid_answer_context?(context)
      request = GenerationOrchestrator::Request.new(
        mode: "answer", actor: actor, room: room, draft_text: "",
        request_id: context["request_id"], confirmed: "1",
        goal_source: "room_instructions",
        expected_goal_revision: context["goal_revision"],
        source_token: context["source_token"], selected_ids: context["selected_ids"],
        reply_target_id: context["reply_target_id"], writing_overrides: context["writing_overrides"],
        knowledge_ids: context["knowledge_ids"])
      plan = GenerationOrchestrator.new(access: RoomContextAccess::Independent.new).revalidate_answer_proof(request: request)
      compiled = GenerationInputContract.build!(plan: plan, request: request)
      ActiveSupport::SecurityUtils.secure_compare(
        compiled.fingerprint, context["fingerprint"])
    rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError, TypeError,
      Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection,
      Errors::InvalidPreset, Errors::ProviderUnavailable, ActiveRecord::RecordNotFound
      false
    end

    # The Send-time proof must reproduce the exact paid selection. Legacy
    # three-field Answer proofs remain valid for default automatic retrieval.
    def self.valid_answer_context?(context)
      return false unless context.is_a?(Hash) && context.keys.all? { |key| key.is_a?(String) }
      base = %w[fingerprint goal_revision request_id]
      selected = (base + %w[reply_target_id selected_ids source_token]).sort
      keys = context.keys.sort
      if context.key?("writing_overrides")
        AnswerRequestPreferences.parse!(context["writing_overrides"])
        keys = keys - ["writing_overrides"]
      end
      if context.key?("knowledge_ids")
        return false unless KnowledgeAssets.valid_ids?(context["knowledge_ids"])
        keys = keys - ["knowledge_ids"]
      end
      return false unless keys == base || keys == selected
      return false unless context["request_id"].is_a?(String) &&
        context["request_id"].match?(LocalBudgetLedger::REQUEST_ID) &&
        context["goal_revision"].is_a?(Integer) && context["goal_revision"].positive? &&
        context["fingerprint"].is_a?(String) &&
        context["fingerprint"].match?(/\A[0-9a-f]{64}\z/)
      return true if keys == base
      ids = context["selected_ids"]
      ids.is_a?(Array) &&
        ids.size.between?(1, ReplyContextBuilder::MAX_MESSAGES) &&
        ids.all? { |id| id.instance_of?(Integer) && id.positive? } &&
        ids.uniq.size == ids.size &&
        context["source_token"].is_a?(String) &&
        context["source_token"].bytesize.between?(20, SourceSelection::MAX_TOKEN_BYTES) &&
        context["reply_target_id"].instance_of?(Integer) &&
        ids.include?(context["reply_target_id"])
    rescue Errors::InvalidSelection
      false
    end
    private_class_method :valid_answer_context?

    # HTML form serialization can convert LF to CRLF on submission. Treat
    # only these two newline encodings as equivalent; edits to any other
    # content, including stray CR, still invalidate the signed source.
    def self.canonical_source(text)
      text.gsub("\r\n", "\n")
    end
    private_class_method :canonical_source

    def self.valid_text?(text)
      text.is_a?(String) && text.present? && text.length <= Message::MAX_BODY_LENGTH &&
        text.bytesize <= 20_000
    end
    private_class_method :valid_text?

    def self.verifier
      ActiveSupport::MessageVerifier.new(
        Rails.application.key_generator.generate_key(PURPOSE, 32),
        digest: "SHA256", serializer: JSON
      )
    end
    private_class_method :verifier
  end
end
