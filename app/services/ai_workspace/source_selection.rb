# frozen_string_literal: true

require "digest"
require "json"
require "set"

module AiWorkspace
  # A short-lived, signed receipt for the exact server-approved preview.
  # A client may REDUCE the bounded set, never inject additional messages.
  # The server rebuilds and reauthorizes after every paid-click request.
  class SourceSelection
    VERSION = 3
    MAX_TOKEN_BYTES = 4_096
    TTL = 10.minutes

    class << self
      def issue(room:, actor:, bundle:, hint:, room_instruction: nil, access: RoomContextAccess.new)
        raise Errors::InvalidSelection, "Invalid source preview." unless valid_bundle?(bundle, room, actor)
        authorize_sources!(room, actor, bundle, access)
        signer.generate(receipt(room: room, actor: actor, bundle: bundle, hint: hint,
          room_instruction: room_instruction), expires_in: TTL)
      end

      def apply!(room:, actor:, bundle:, hint:, source_token: nil, selected_ids: nil,
        room_instruction: nil, access: RoomContextAccess.new)
        raise Errors::InvalidSelection, "Invalid source preview." unless valid_bundle?(bundle, room, actor)
        authorize_sources!(room, actor, bundle, access)
        return bundle if source_token.nil? && selected_ids.nil? && room_instruction.nil?

        unless source_token.is_a?(String) &&
            source_token.bytesize.between?(1, MAX_TOKEN_BYTES) &&
            valid_bundle?(bundle, room, actor) &&
            AiWorkspace::RoomInstructionContextV1.valid_for_bundle?(room_instruction, bundle) &&
            selected_ids.is_a?(Array) &&
            selected_ids.size.between?(1, ReplyContextBuilder::MAX_MESSAGES) &&
            selected_ids.all? { |id| id.instance_of?(Integer) && id.positive? } &&
            selected_ids.uniq.length == selected_ids.length
          raise Errors::InvalidSelection, "Invalid source selection."
        end

        recorded = signer.verified(source_token)
        current = receipt(room: room, actor: actor, bundle: bundle, hint: hint,
          room_instruction: room_instruction)
        unless recorded.is_a?(Hash) && recorded == current &&
            (selected_ids - bundle.source_ids).empty?
          raise Errors::InvalidSelection, "Source review expired or context changed."
        end

        chosen = selected_ids.to_set
        rows = bundle.rows.select { |row| chosen.include?(row.message_id) }.freeze
        # A contextual reply must still contain at least one currently present
        # participant's incoming message, not only the author's own notes.
        unless rows.any? { |row| row.speaker != "you" }
          raise Errors::InvalidSelection, "Select at least one incoming message."
        end

        ids = rows.map(&:message_id).freeze
        ReplyContextBuilder::Bundle.new(
          version: bundle.version, room_id: bundle.room_id, actor_id: bundle.actor_id,
          rows: rows, source_ids: ids, characters: rows.sum { |row| row.text.length },
          omitted: bundle.omitted + bundle.rows.length - rows.length,
          retrieval_version: bundle.retrieval_version, scanned_messages: bundle.scanned_messages,
          selection_reasons: bundle.selection_reasons.slice(*ids).freeze
        ).freeze
      rescue ActiveSupport::MessageVerifier::InvalidSignature,
        ArgumentError, TypeError
        raise Errors::InvalidSelection, "Invalid or expired source review."
      end

      # This receipt is intentionally a different scope from the automatic
      # subset token and the local extractive summary token. Only the free
      # Answer preview issues it; dispatch and Send rebuild the exact IDs.
      def issue_explicit!(room:, actor:, bundle:, hint:, access:)
        validate_explicit_bundle!(bundle, room, actor)
        authorize_sources!(room, actor, bundle, access)
        explicit_signer.generate(receipt(room: room, actor: actor, bundle: bundle,
          hint: hint), expires_in: TTL)
      end

      def explicit_token?(token)
        token.is_a?(String) && token.bytesize.between?(1, MAX_TOKEN_BYTES) &&
          explicit_signer.verified(token).is_a?(Hash)
      rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError, TypeError
        false
      end

      def apply_explicit!(room:, actor:, bundle:, hint:, source_token:, selected_ids:, access:)
        validate_explicit_bundle!(bundle, room, actor)
        authorize_sources!(room, actor, bundle, access)
        unless explicit_token?(source_token) &&
            selected_ids.is_a?(Array) && selected_ids.size == bundle.source_ids.size &&
            selected_ids.sort == bundle.source_ids.sort &&
            explicit_signer.verified(source_token) == receipt(room: room, actor: actor,
              bundle: bundle, hint: hint)
          raise Errors::InvalidSelection, "Historical source review expired or changed."
        end
        bundle
      rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError, TypeError
        raise Errors::InvalidSelection, "Invalid historical source review."
      end

      private

      def explicit_signer
        Rails.application.message_verifier("ai-workspace/explicit-answer-source-selection/v1")
      end

      def validate_explicit_bundle!(bundle, room, actor)
        unless valid_bundle?(bundle, room, actor) &&
            bundle.rows.any? { |row| row.speaker != "you" } &&
            bundle.source_ids.all? { |id| bundle.selection_reasons[id] == "explicit_history_selection" }
          raise Errors::InvalidSelection, "Invalid historical source preview."
        end
      end

      # Keep the legacy gate until every provider and Send path is migrated.
      # Independently verify that all referenced rows still belong to allowed authors.
      def authorize_sources!(room, actor, bundle, access)
        access.authorize!(room: room, actor: actor)
        permitted = ContextAuthorPolicy.new.resolve(room: room, actor: actor)
        ids = bundle.source_ids
        unless ids == bundle.rows.map(&:message_id) && ids.uniq == ids
          raise Errors::InvalidSelection, "Invalid source preview."
        end
        current_ids = room.messages.where(id: ids, user_id: permitted.allowed_author_ids).pluck(:id)
        unless current_ids.sort == ids.sort
          raise Errors::ConsentRequired, "Source access changed. Review context again."
        end
      end

      def signer
        Rails.application.message_verifier("ai-workspace/source-selection/v1")
      end

      def valid_bundle?(bundle, room, actor)
        bundle.is_a?(ReplyContextBuilder::Bundle) &&
          bundle.room_id == room.id && bundle.actor_id == actor.id &&
          bundle.source_ids.size.between?(1, ReplyContextBuilder::MAX_MESSAGES)
      end

      def receipt(room:, actor:, bundle:, hint:, room_instruction: nil)
        # Do not put excerpts, grants or personal identifiers in the token.
        # A hash of the bounded excerpts detects edits, deletion or DLP changes.
        {
          "version" => VERSION,
          "room_id" => room.id, "actor_id" => actor.id,
          "members" => room.participants.distinct.pluck(:user_id).sort,
          "grant_sha256" => ContextAuthorPolicy.new.fingerprint(room: room, actor: actor),
          "hint_sha256" => Digest::SHA256.hexdigest(ContextReplyPromptV1.validate_hint!(hint)),
          "room_instruction" => room_instruction ? [
            room_instruction.revision_number, room_instruction.sha256
          ] : nil,
          "context_sha256" => Digest::SHA256.hexdigest(
            JSON.generate([
              bundle.retrieval_version, bundle.scanned_messages, bundle.omitted,
              bundle.rows.map { |row|
                [row.message_id, row.speaker, row.text, row.truncated,
                  row.source_characters, row.source_spans, row.source_version]
              }
            ])
          )
        }
      end
    end
  end
end
