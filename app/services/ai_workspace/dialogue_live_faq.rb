# frozen_string_literal: true

module AiWorkspace
  # Local single-entry FAQ format. Sharing alone does not authorize delivery.
  # The caller holds the room lock during both live evidence captures.
  class DialogueLiveFaq
    FORMAT = /\AFAQ\/1\nQ: ([^\r\n]+)\nA: ([^\r\n]+)\z/

    Match = Struct.new(:hmac, :asset_id, :asset_revision, :answer, :question, keyword_init: true) do
      def initialize(**attributes)
        super
        self.hmac = hmac.dup.freeze
        self.answer = answer.dup.freeze
        self.question = question.dup.freeze
        freeze
      end
    end

    # Both callers hold the room lock. Never expose a peer's examples or
    # choose arbitrarily between duplicate questions, even for identical answers.
    def self.grouped_entries(room:, actor:, receipt:)
      return {} unless receipt
      snapshot = KnowledgeAssets.new.revalidate!(room: room, actor: actor, receipt: receipt)
      owned = AiKnowledgeAsset.where(room_id: room.id, owner_id: actor.id,
        id: receipt.fetch("ids")).pluck(:id, :lock_version).to_h
      snapshot.rows.filter_map do |row|
        next unless owned[row.id] == row.revision
        entry = FORMAT.match(row.text)
        next unless entry && entry[1].strip == entry[1] &&
          entry[2].present? && entry[2].strip == entry[2] && !row.text.match?(/[\p{Cf}\u0000-\u0009\u000b-\u001f\u007f]/)
        [row, entry]
      end.group_by { |_, entry| entry[1] }
    end
    private_class_method :grouped_entries

    def self.preview(room:, actor:, receipt:)
      grouped_entries(room: room, actor: actor, receipt: receipt).map do |question, entries|
        {question: question, answer: entries.one? ? entries.first.last[2] : nil,
          sources: entries.map { |row, _| {ref: row.ref, revision: row.revision} }}
      end
    end

    def self.match!(room:, actor:, receipt:, question:, request_hmac:)
      matches = grouped_entries(room: room, actor: actor, receipt: receipt)[question]
      return unless matches&.one?
      row, entry = matches.first
      identity = [1, room.id, actor.id, request_hmac, receipt.fetch("fingerprint"), row.id, row.revision, row.text]
      key = Rails.application.key_generator.generate_key("ai-dialogue-live-faq-v1", 32)
      Match.new(hmac: OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(identity)),
        asset_id: row.id, asset_revision: row.revision, answer: entry[2], question: entry[1])
    end
  end
end
