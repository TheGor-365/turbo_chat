# frozen_string_literal: true

require "json"
require "openssl"

module AiWorkspace
  # C1 / UX5b.2c: bind explicit draft and Answer reviews to the exact
  # provider request. This is not consent, a reservation, or Send authority.
  # Client enforcement remains a separate migration step.
  class PreparedSpendReview
    VERSION = 1
    TTL = 10.minutes
    MAX_TOKEN_BYTES = 4096

    LegacyContext = Struct.new(:bundle, :hint, :room_instruction, :kind,
      :grant_fingerprint, :sources, :transport, :personal_revision, keyword_init: true)
    LegacyReview = Struct.new(:token, :request_id, :context, keyword_init: true)

    class << self
      # Read-only preparation for the legacy Reply/Task migration. Callers must
      # display this exact context, then require explicit consent and reserve
      # separately. Neither operation below can dispatch or reserve.
      def issue_legacy_context!(actor:, room:, request_id:, personal_revision:, **selection)
        context = legacy_context!(actor: actor, room: room,
          personal_revision: personal_revision, **selection)
        receipt = legacy_receipt(actor: actor, room: room, context: context, request_id: request_id)
        LegacyReview.new(token: signer.generate(receipt, expires_in: TTL),
          request_id: request_id, context: context).freeze
      end

      def verify_legacy_context!(token:, actor:, room:, request_id:, personal_revision:, **selection)
        unless token.is_a?(String) && token.bytesize.between?(1, MAX_TOKEN_BYTES)
          raise Errors::InvalidSelection, "Invalid or expired prepared review."
        end
        context = legacy_context!(actor: actor, room: room,
          personal_revision: personal_revision, **selection)
        expected = legacy_receipt(actor: actor, room: room, context: context, request_id: request_id)
        unless signer.verified(token) == expected
          raise Errors::InvalidSelection, "Prepared review changed or expired."
        end
        context
      rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError, TypeError
        raise Errors::InvalidSelection, "Invalid or expired prepared review."
      end

      def issue_own_draft!(actor:, room:, prepared:, request_id:, personal_revision:)
        signer.generate(receipt(actor: actor, room: room, prepared: prepared,
          request_id: request_id, personal_revision: personal_revision), expires_in: TTL)
      end

      def verify_own_draft!(token:, actor:, room:, prepared:, request_id:, personal_revision:)
        unless token.is_a?(String) && token.bytesize.between?(1, MAX_TOKEN_BYTES)
          raise Errors::InvalidSelection, "Invalid or expired prepared review."
        end
        expected = receipt(actor: actor, room: room, prepared: prepared,
          request_id: request_id, personal_revision: personal_revision)
        unless signer.verified(token) == expected
          raise Errors::InvalidSelection, "Prepared review changed or expired."
        end
        true
      rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError, TypeError
        raise Errors::InvalidSelection, "Invalid or expired prepared review."
      end

      def issue_answer!(actor:, room:, compiled:, request_id:, personal_revision:)
        signer.generate(answer_receipt(actor: actor, room: room, compiled: compiled,
          request_id: request_id, personal_revision: personal_revision), expires_in: TTL)
      end

      def verify_answer!(token:, actor:, room:, compiled:, request_id:, personal_revision:)
        unless token.is_a?(String) && token.bytesize.between?(1, MAX_TOKEN_BYTES)
          raise Errors::InvalidSelection, "Invalid or expired prepared review."
        end
        expected = answer_receipt(actor: actor, room: room, compiled: compiled,
          request_id: request_id, personal_revision: personal_revision)
        unless signer.verified(token) == expected
          raise Errors::InvalidSelection, "Prepared review changed or expired."
        end
        true
      rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError, TypeError
        raise Errors::InvalidSelection, "Invalid or expired prepared review."
      end

      def issue_contextual_draft!(actor:, room:, prepared:, snapshot:, request_id:, personal_revision:)
        signer.generate(contextual_receipt(actor: actor, room: room, prepared: prepared,
          snapshot: snapshot, request_id: request_id, personal_revision: personal_revision), expires_in: TTL)
      end

      def verify_contextual_draft!(token:, actor:, room:, prepared:, snapshot:, request_id:, personal_revision:)
        unless token.is_a?(String) && token.bytesize.between?(1, MAX_TOKEN_BYTES)
          raise Errors::InvalidSelection, "Invalid or expired prepared review."
        end
        expected = contextual_receipt(actor: actor, room: room, prepared: prepared,
          snapshot: snapshot, request_id: request_id, personal_revision: personal_revision)
        unless signer.verified(token) == expected
          raise Errors::InvalidSelection, "Prepared review changed or expired."
        end
        true
      rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError, TypeError
        raise Errors::InvalidSelection, "Invalid or expired prepared review."
      end

      private

      def legacy_context!(actor:, room:, personal_revision:, kind: nil, hint: nil,
        source_token: nil, selected_ids: nil, include_room_instructions: nil,
        access: RoomContextAccess.new)
        unless actor&.persisted? && room&.persisted? &&
            personal_revision.is_a?(Integer) && personal_revision >= 0
          raise Errors::InvalidSelection, "Invalid prepared context review."
        end
        ConversationTaskV1.fetch!(kind) unless kind.nil?
        note = ContextReplyPromptV1.validate_hint!(hint).freeze
        include_instruction = RoomInstructionContextV1.opted_in!(include_room_instructions)
        ActiveRecord::Base.uncached do
          capture = lambda do
            room.reload
            PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
            policy = ContextAuthorPolicy.new
            grant = policy.fingerprint(room: room, actor: actor)
            instruction = include_instruction ? RoomInstructionContextV1.load!(room: room, actor: actor) : nil
            bundle = ReplyContextBuilder.new(access: access).build(room: room, actor: actor, hint: note)
            bundle = SourceSelection.apply!(room: room, actor: actor, bundle: bundle,
              hint: note, source_token: source_token, selected_ids: selected_ids,
              room_instruction: instruction, access: access)
            sources = ContextualDraftReceipt.capture!(actor: actor, room: room, source_ids: bundle.source_ids)
            transport = if kind.nil?
              Providers::XaiResponses.compile_reply(bundle, hint: note, room_instruction: instruction)
            else
              Providers::XaiResponses.compile_context_task(bundle, kind: kind,
                hint: note, room_instruction: instruction)
            end
            unless policy.fingerprint(room: room.reload, actor: actor) == grant
              raise Errors::InvalidSelection, "Context permissions changed."
            end
            PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
            LegacyContext.new(bundle: bundle, hint: note, room_instruction: instruction,
              kind: kind&.dup&.freeze, grant_fingerprint: grant.freeze, sources: sources,
              transport: transport, personal_revision: personal_revision).freeze
          end
          first = capture.call
          current = capture.call
          unless first == current
            raise Errors::InvalidSelection, "Room context changed during preparation."
          end
          current
        end
      rescue Providers::XaiResponses::ProviderUnavailable, ActiveRecord::RecordNotFound
        raise Errors::InvalidSelection, "Invalid prepared context review."
      end

      def legacy_receipt(actor:, room:, context:, request_id:)
        unless request_id.is_a?(String) && request_id.match?(PostgresUsageLedger::REQUEST_ID)
          raise Errors::InvalidSelection, "Invalid prepared context request."
        end
        digest = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base,
          JSON.generate(["prepared-spend-legacy-context/v1", context.transport.fetch(:body),
            context.transport.fetch(:request_envelope),
            context.kind, context.grant_fingerprint, context.sources,
            context.bundle.retrieval_version, context.bundle.scanned_messages,
            context.bundle.omitted]))
        {
          "version" => VERSION, "scope" => "legacy_context",
          "actor_id" => actor.id, "room_id" => room.id,
          "request_id" => request_id, "personal_revision" => context.personal_revision,
          "purpose" => context.kind.nil? ? "reply_proposal" : "conversation_outcome",
          "model" => context.transport.fetch(:model),
          "reserved_ticks" => PostgresUsageLedger::REQUEST_TICKS,
          "transport_hmac" => digest
        }
      end

      def contextual_receipt(actor:, room:, prepared:, snapshot:, request_id:, personal_revision:)
        unless actor&.persisted? && room&.persisted? &&
            room.reload.is_private? && room.accessible_to?(actor) &&
            request_id.is_a?(String) && request_id.match?(PostgresUsageLedger::REQUEST_ID) &&
            personal_revision.is_a?(Integer) && personal_revision >= 0 &&
            snapshot.is_a?(ContextualDraftPreflight::Snapshot) && snapshot.input &&
            snapshot.personal_revision == personal_revision
          raise Errors::InvalidSelection, "Invalid prepared contextual review."
        end
        PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
        preflight = ContextualDraftPreflight.new
        preflight.revalidate!(snapshot: snapshot, actor: actor, room: room, prepared: prepared)
        transport = Providers::XaiResponses.compile_contextual_draft(prepared,
          bundle: snapshot.bundle, room_id: room.id, actor_id: actor.id, knowledge: snapshot.knowledge,
          room_instruction: snapshot.room_instruction)
        sources = ContextualDraftReceipt.capture!(actor: actor, room: room,
          source_ids: snapshot.bundle.source_ids, knowledge_receipt: snapshot.knowledge&.receipt,
          instruction_revision: snapshot.room_instruction&.revision_number)
        preflight.revalidate!(snapshot: snapshot, actor: actor, room: room, prepared: prepared)
        # Bind full source versions as well as the actual excerpts used by
        # transport; changes beyond a truncated excerpt invalidate review.
        digest = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base,
          JSON.generate(["prepared-spend-contextual-draft/v1", transport.fetch(:body),
            transport.fetch(:request_envelope),
            prepared.preset_snapshot, snapshot.grant_fingerprint, snapshot.selected_ids, sources]))
        {
          "version" => VERSION, "scope" => "contextual_draft",
          "actor_id" => actor.id, "room_id" => room.id,
          "request_id" => request_id, "personal_revision" => personal_revision,
          "purpose" => "beautify", "model" => transport.fetch(:model),
          "reserved_ticks" => PostgresUsageLedger::REQUEST_TICKS,
          "transport_hmac" => digest
        }
      rescue Providers::XaiResponses::ProviderUnavailable
        raise Errors::InvalidSelection, "Invalid prepared contextual review."
      end

      def answer_receipt(actor:, room:, compiled:, request_id:, personal_revision:)
        unless actor&.persisted? && room&.persisted? &&
            room.reload.is_private? && room.accessible_to?(actor) &&
            request_id.is_a?(String) && request_id.match?(PostgresUsageLedger::REQUEST_ID) &&
            personal_revision.is_a?(Integer) && personal_revision >= 0 &&
            compiled.is_a?(GenerationInputContract::Compiled) &&
            compiled.actor_id == actor.id && compiled.room_id == room.id
          raise Errors::InvalidSelection, "Invalid prepared Answer review."
        end
        PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
        transport = Providers::XaiResponses.compile_answer(compiled)
        # The existing fingerprint binds authorized sources, consent, goal,
        # effective preference revision, selection and request identity.
        # Key both it and the exact transport body; no raw context in token.
        digest = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base,
          JSON.generate(["prepared-spend-answer/v1", transport.fetch(:body),
            transport.fetch(:request_envelope),
            compiled.fingerprint]))
        {
          "version" => VERSION, "scope" => "answer",
          "actor_id" => actor.id, "room_id" => room.id,
          "request_id" => request_id, "personal_revision" => personal_revision,
          "purpose" => "contextual_answer",
          "model" => transport.fetch(:model),
          "reserved_ticks" => PostgresUsageLedger::REQUEST_TICKS,
          "transport_hmac" => digest
        }
      rescue Providers::XaiResponses::ProviderUnavailable
        raise Errors::InvalidSelection, "Invalid prepared Answer review."
      end

      def signer
        Rails.application.message_verifier("ai-workspace/prepared-spend-review/v1")
      end

      def receipt(actor:, room:, prepared:, request_id:, personal_revision:)
        unless actor&.persisted? && room&.persisted? &&
            room.reload.accessible_to?(actor) &&
            request_id.is_a?(String) && request_id.match?(PostgresUsageLedger::REQUEST_ID) &&
            personal_revision.is_a?(Integer) && personal_revision >= 0
          raise Errors::InvalidSelection, "Invalid prepared review."
        end
        PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
        transport = Providers::XaiResponses.compile_own_draft(prepared)
        # No raw prompt, draft or unkeyed content digest in the signed token.
        digest = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base,
          JSON.generate(["prepared-spend-review/v1", transport.fetch(:body),
            transport.fetch(:request_envelope),
            prepared.preset_snapshot, prepared.target_locale,
            prepared.writing_language, prepared.writing_tone]))
        {
          "version" => VERSION, "scope" => "own_draft",
          "actor_id" => actor.id, "room_id" => room.id,
          "request_id" => request_id, "personal_revision" => personal_revision,
          "purpose" => prepared.operation == "translate" ? "translation" : "beautify",
          "model" => transport.fetch(:model),
          "reserved_ticks" => PostgresUsageLedger::REQUEST_TICKS,
          "transport_hmac" => digest
        }
      end
    end
  end
end
