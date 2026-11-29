# frozen_string_literal: true

require "json"
require "openssl"

module AiWorkspace
  # Metadata-only receipt for an exact authorized set of historical sources.
  # Capture before dispatch and recheck after inference and at explicit Send.
  # No draft or historical message body is stored in the signed proof.
  class ContextualDraftReceipt
    def self.capture!(actor:, room:, source_ids:)
      ActiveRecord::Base.uncached do
        raise Errors::InvalidSelection, "Invalid context sources." unless valid_ids?(source_ids)
        room.reload
        policy = ContextAuthorPolicy.new
        fingerprint = policy.fingerprint(room: room, actor: actor)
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
          policy.fingerprint(room: room.reload, actor: actor) == fingerprint
        digest = OpenSSL::HMAC.hexdigest("SHA256",
          Rails.application.key_generator.generate_key("contextual-draft-receipt-v1", 32),
          JSON.generate([room.id, actor.id, fingerprint, versions]))
        { "source_ids" => source_ids.dup.freeze, "fingerprint" => digest.freeze }.freeze
      end
    end

    def self.valid_shape?(receipt)
      receipt.is_a?(Hash) && receipt.keys.sort == %w[fingerprint source_ids] &&
        valid_ids?(receipt["source_ids"]) && receipt["fingerprint"].is_a?(String) &&
        receipt["fingerprint"].match?(/\A[0-9a-f]{64}\z/)
    end

    def self.valid?(receipt:, actor:, room:)
      return false unless valid_shape?(receipt)
      fresh = capture!(actor: actor, room: room, source_ids: receipt.fetch("source_ids"))
      ActiveSupport::SecurityUtils.secure_compare(fresh.fetch("fingerprint"), receipt.fetch("fingerprint"))
    rescue Errors::InvalidSelection, Errors::Unauthorized, Errors::ConsentRequired,
      ActiveRecord::RecordNotFound
      false
    end

    def self.valid_ids?(ids)
      ids.is_a?(Array) && ids.size.between?(1, ReplyContextBuilder::MAX_MESSAGES) &&
        ids.all? { |id| id.instance_of?(Integer) && id.positive? } && ids.uniq.size == ids.size
    end
    private_class_method :valid_ids?
  end
end
