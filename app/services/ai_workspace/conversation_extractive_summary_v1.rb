# frozen_string_literal: true

require "digest"

module AiWorkspace
  # C1/T5: versioned, local, extractive blocks over eligible source history.
  # No persistence, inference, knowledge upload, budget, or Send. The caller
  # cannot pass source IDs: every page is derived from the current inventory.
  # This is a building block for rolling summaries, NOT a semantic summary,
  # complete-history provider envelope or authorization for cached reuse.
  class ConversationExtractiveSummaryV1
    VERSION = 1
    PAGE_SIZE = 8
    MAX_CHARS = ReplyContextBuilder::MAX_CONTEXT_CHARS
    TOKEN_TTL = 5.minutes
    MAX_TOKEN_BYTES = 4_096

    def initialize(snapshot: ConversationCoverageSnapshotV2.new(
      access: RoomContextAccess::Independent.new))
      @snapshot = snapshot
    end

    # Pass the returned review_token for subsequent pages or re-reading a
    # previously reviewed page. Every access rebuilds the inventory. A token
    # never substitutes for fresh permissions, DLP or source version checks.
    def call(room:, actor:, page: 1, query: "", token: nil)
      unless page.instance_of?(Integer) &&
          page.between?(1, ConversationCoverageSnapshotV2::MAX_MESSAGES)
        raise Errors::InvalidSelection, "Invalid summary page."
      end
      note = ContextReplyPromptV1.validate_hint!(query)
      terms = ContextRelevanceV2.terms(note)
      ActiveRecord::Base.uncached do
        build_page(room: room, actor: actor, page: page, terms: terms,
          note: note, token: token)
      end
    rescue ActiveSupport::MessageVerifier::InvalidSignature
      raise Errors::InvalidSelection, "Summary review expired or changed."
    end

    private

    def build_page(room:, actor:, page:, terms:, note:, token:)
      before = @snapshot.build(room: room, actor: actor)
      eligible = before.sources.size
      pages = [(eligible + PAGE_SIZE - 1) / PAGE_SIZE, 1].max
      raise Errors::InvalidSelection, "Summary page unavailable." if page > pages

      receipt = {
        "version" => VERSION, "retrieval_version" => ReplyContextBuilder::RETRIEVAL_VERSION,
        "room_id" => room.id, "actor_id" => actor.id,
        "snapshot_version" => before.version, "source_sha256" => before.source_sha256,
        "consent_sha256" => before.consent_sha256,
        "query_sha256" => Digest::SHA256.hexdigest(note),
        "page_size" => PAGE_SIZE, "max_chars" => MAX_CHARS
      }
      if page > 1 || !token.nil?
        unless token.instance_of?(String) && token.bytesize.between?(1, MAX_TOKEN_BYTES) &&
            signer.verified(token) == receipt
          raise Errors::InvalidSelection, "Summary review expired or changed."
        end
      end

      selected = before.sources.slice((page - 1) * PAGE_SIZE, PAGE_SIZE) || []
      # Reuse the independent per-author policy used by coverage. Restrict
      # SQL before reading any bodies; never load attachments or withheld rows.
      policy = ContextAuthorPolicy.new
      allowed = policy.resolve(room: room.reload, actor: actor).allowed_author_ids
      members = room.participants.distinct.pluck(:user_id).sort
      by_id = room.messages.where(id: selected.map(&:message_id), user_id: allowed)
        .pluck(:id, :user_id, :body, :updated_at).to_h { |id, *rest| [id, rest] }

      priority = selected.map do |source|
        row = by_id[source.message_id]
        raise Errors::InvalidSelection, "Summary source changed." unless row
        author, body, updated_at = row
        checked = Preprocessors::Text.call(body)
        unless author == source.author_id && checked.warnings.empty? &&
            Digest::SHA256.hexdigest(body) == source.body_sha256 &&
            updated_at&.utc&.iso8601(6) == source.updated_at
          raise Errors::InvalidSelection, "Summary source changed."
        end
        [{ id: source.message_id, author: author, updated_at: source.updated_at,
          text: checked.text.strip.freeze }.freeze, "extractive_source"].freeze
      end

      # Reserve a share for every source in this page, then redistribute
      # spare characters via the existing deterministic packer. Pages are
      # ordered by stable message ID, not a claim about event timestamps.
      packed = ContextTextPacking.pack(priority: priority, max_rows: PAGE_SIZE,
        max_chars: MAX_CHARS, initial_chars: MAX_CHARS / [selected.size, 1].max,
        terms: terms)
      entries = packed.map do |item, _reason, excerpt|
        {
          id: item.fetch(:id), ref: "M#{item.fetch(:id)}".freeze,
          updated_at: item.fetch(:updated_at),
          speaker: (item.fetch(:author) == actor.id ? "you" :
            "participant_#{members.index(item.fetch(:author)) + 1}").freeze,
          text: excerpt.text, truncated: excerpt.truncated,
          source_characters: excerpt.source_characters,
          source_spans: excerpt.source_spans
        }.freeze
      end.freeze

      # Fail closed even if an unselected source changed (including edits
      # bypassing updated_at) or a grant was revoked and re-issued.
      after = @snapshot.build(room: room, actor: actor)
      unless before.room_id == after.room_id && before.actor_id == after.actor_id &&
          before.source_sha256 == after.source_sha256 &&
          before.consent_sha256 == after.consent_sha256 &&
          entries.map { |entry| entry[:id] } == selected.map(&:message_id)
        raise Errors::InvalidSelection, "Summary history or permissions changed."
      end

      {
        version: VERSION, state: "local_extractive_review_not_ai",
        order: "message_id_ascending_not_event_time",
        coverage: {
          total_messages: before.total_messages, eligible_sources: eligible,
          excluded_messages: before.total_messages - eligible,
          represented_sources: entries.size, omitted_eligible_sources: eligible - entries.size,
          truncated_sources: entries.count { |entry| entry[:truncated] },
          represented_source_characters: entries.sum { |entry|
            entry[:source_spans].sum { |left, right| right - left }
          },
          rendered_characters: entries.sum { |entry| entry[:text].length },
          full_history_covered: false
        }.freeze,
        page: page, total_pages: pages, has_more: page < pages,
        sources: entries, review_token: (token || signer.generate(receipt, expires_in: TOKEN_TTL)).freeze,
        provider_called: false, budget_reserved: false, message_sent: false,
        requires_human_review: true
      }.freeze
    end

    def signer
      Rails.application.message_verifier("ai-workspace/conversation-extractive-summary/v1")
    end
  end
end
