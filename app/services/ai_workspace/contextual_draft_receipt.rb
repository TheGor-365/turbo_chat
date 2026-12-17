# frozen_string_literal: true

require "json"
require "openssl"

module AiWorkspace
  # Metadata-only receipt for an exact authorized set of historical sources.
  # Capture before dispatch and recheck after inference and at explicit Send.
  # No draft or historical message body is stored in the signed proof.
  class ContextualDraftReceipt
    def self.capture!(actor:, room:, source_ids:, knowledge_receipt: nil, instruction_revision: nil)
      ActiveRecord::Base.uncached do
        unless valid_ids?(source_ids) || (source_ids == [] && (knowledge_receipt || instruction_revision))
          raise Errors::InvalidSelection, "Invalid context sources."
        end
        if knowledge_receipt
          KnowledgeAssets.new.revalidate!(room: room, actor: actor, receipt: knowledge_receipt)
        end
        room.reload
        policy = ContextAuthorPolicy.new
        fingerprint = policy.fingerprint(room: room, actor: actor)
        members = membership_versions(room)
        instruction = instruction_snapshot!(room, actor, instruction_revision)
        allowed = policy.resolve(room: room, actor: actor).allowed_author_ids
        messages = room.messages.where(id: source_ids, user_id: allowed).index_by(&:id)
        raise Errors::InvalidSelection, "Context source unavailable." unless messages.size == source_ids.size
        versions = source_ids.map do |id|
          message = messages.fetch(id)
          checked = Preprocessors::Text.call(message.body)
          raise Errors::InvalidSelection, "Sensitive context source." if checked.warnings.any?
          [id, message.user_id, message.updated_at.utc.iso8601(6), checked.text]
        end
        raise Errors::InvalidSelection, "Context permissions changed." unless
          policy.fingerprint(room: room.reload, actor: actor) == fingerprint &&
          membership_versions(room) == members &&
          instruction_snapshot!(room, actor, instruction_revision) == instruction
        digest = OpenSSL::HMAC.hexdigest("SHA256",
          Rails.application.key_generator.generate_key("contextual-draft-receipt-v1", 32),
          JSON.generate([room.id, actor.id, fingerprint, members, versions] +
            (instruction ? [[instruction.revision_number, instruction.sha256]] : [])))
        { "source_ids" => source_ids.dup.freeze, "fingerprint" => digest.freeze }
          .merge(knowledge_receipt ? { "knowledge" => knowledge_receipt } : {})
          .merge(instruction ? { "instruction_revision" => instruction.revision_number } : {}).freeze
      end
    end

    def self.valid_shape?(receipt)
      return false unless receipt.is_a?(Hash) &&
        [%w[fingerprint source_ids], %w[fingerprint knowledge source_ids],
          %w[fingerprint instruction_revision source_ids],
          %w[fingerprint instruction_revision knowledge source_ids]].include?(receipt.keys.sort) &&
        receipt["fingerprint"].is_a?(String) && receipt["fingerprint"].match?(/\A[0-9a-f]{64}\z/)
      if receipt.key?("instruction_revision")
        revision = receipt["instruction_revision"]
        return false unless revision.instance_of?(Integer) && revision.between?(1, 1_000_000_000)
      end
      if receipt.key?("knowledge")
        knowledge = receipt["knowledge"]
        return false unless knowledge.is_a?(Hash) && knowledge.keys.sort == %w[fingerprint ids] &&
          KnowledgeAssets.valid_ids?(knowledge["ids"]) && knowledge["fingerprint"].is_a?(String) &&
          knowledge["fingerprint"].match?(/\A[0-9a-f]{64}\z/)
        return receipt["source_ids"] == [] || valid_ids?(receipt["source_ids"])
      end
      valid_ids?(receipt["source_ids"]) || (receipt["source_ids"] == [] && receipt.key?("instruction_revision"))
    end

    def self.valid?(receipt:, actor:, room:)
      return false unless valid_shape?(receipt)
      fresh = capture!(actor: actor, room: room, source_ids: receipt.fetch("source_ids"),
        knowledge_receipt: receipt["knowledge"], instruction_revision: receipt["instruction_revision"])
      ActiveSupport::SecurityUtils.secure_compare(fresh.fetch("fingerprint"), receipt.fetch("fingerprint"))
    rescue Errors::InvalidSelection, Errors::Unauthorized, Errors::ConsentRequired,
      ActiveRecord::RecordNotFound
      false
    end

    def self.instruction_snapshot!(room, actor, revision)
      return nil if revision.nil?
      unless revision.instance_of?(Integer) && revision.between?(1, 1_000_000_000)
        raise Errors::InvalidSelection
      end
      snapshot = RoomInstructionContextV1.load!(room: room, actor: actor)
      raise Errors::InvalidSelection unless snapshot.revision_number == revision
      snapshot
    end
    private_class_method :instruction_snapshot!

    def self.membership_versions(room)
      room.participants.order(:id).pluck(:id, :user_id, :created_at)
        .map { |id, user_id, time| [id, user_id, time.utc.iso8601(6)] }
    end
    private_class_method :membership_versions

    def self.valid_ids?(ids)
      ids.is_a?(Array) && ids.size.between?(1, ReplyContextBuilder::MAX_MESSAGES) &&
        ids.all? { |id| id.instance_of?(Integer) && id.positive? } && ids.uniq.size == ids.size
    end
    private_class_method :valid_ids?
  end
end
