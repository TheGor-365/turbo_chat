# frozen_string_literal: true

require "json"
require "openssl"

module AiWorkspace
  # C1 / UX5b.2c: bind explicit draft and Answer reviews to the exact
  # provider request. This is not consent, a reservation, or Send authority.
  # Contextual editing and client enforcement are separate migration steps.
  class PreparedSpendReview
    VERSION = 1
    TTL = 10.minutes
    MAX_TOKEN_BYTES = 4096

    class << self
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

      private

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
