# frozen_string_literal: true

module AiWorkspace
  # H3g.1: bounded, deterministic retrieval with recent conversation anchors
  # and older keyword-matched evidence. PostgreSQL remains source of truth.
  # Never treat lexical matches as factual verification or full-history RAG.
  class ReplyContextBuilder
    VERSION = 1 # Provider input contract unchanged.
    RETRIEVAL_VERSION = 2
    CANDIDATE_LIMIT = 240
    RECENT_ANCHORS = 3
    HISTORICAL_HITS = 3
    MAX_MESSAGES = 9
    MAX_MESSAGE_CHARS = 420
    MAX_CONTEXT_CHARS = 2_400

    Row = Struct.new(:message_id, :speaker, :text, :truncated, keyword_init: true)
    Bundle = Struct.new(:version, :room_id, :actor_id, :rows,
      :source_ids, :characters, :omitted, :retrieval_version,
      :scanned_messages, :selection_reasons, keyword_init: true)

    def initialize(access: RoomContextAccess.new, author_policy: ContextAuthorPolicy.new)
      @access = access
      @author_policy = author_policy
    end

    # A validated note can refine old-context retrieval without granting
    # additional access. The service re-runs this builder after budget reserve.
    def build(room:, actor:, hint: nil, draft_text: nil)
      @access.authorize!(room: room, actor: actor)
      member_ids = room.participants.distinct.pluck(:user_id).sort
      raise Errors::Unauthorized, "Conversation unavailable." unless member_ids.include?(actor.id)

      # Defense in depth: retain the legacy gate until downstream receipt and
      # provider authorization are migrated, but restrict retrieval independently.
      permitted = @author_policy.resolve(room: room, actor: actor)
      allowed_author_ids = member_ids & permitted.allowed_author_ids
      note = ContextReplyPromptV1.validate_hint!(hint)
      if draft_text
        checked = Preprocessors::Text.call(draft_text)
        raise Errors::InvalidSelection, "Sensitive draft data." if checked.warnings.any?
      end
      # Query is bounded to this room and currently participating authors.
      # No attachment associations, blobs, files or messages from other rooms.
      candidates = room.messages.where(user_id: allowed_author_ids)
        .where("NULLIF(BTRIM(messages.body), '') IS NOT NULL")
        .order(created_at: :desc, id: :desc)
        .limit(CANDIDATE_LIMIT)
        .select(:id, :room_id, :user_id, :body, :created_at).to_a

      # DLP checks the WHOLE source before truncation; never seed relevance
      # from a private address/token or include a flagged message.
      safe = candidates.filter_map do |message|
        begin
          normalized = Preprocessors::Text.call(message.body)
          next if normalized.warnings.any?
          original = normalized.text.strip
          next if original.empty?
          { id: message.id, user_id: message.user_id,
            at: message.created_at, text: original.freeze }.freeze
        rescue Errors::InvalidSelection
          nil
        end
      end
      latest_incoming = safe.find { |item| item[:user_id] != actor.id }
      unless latest_incoming || draft_text
        raise Errors::InvalidSelection, "No usable incoming message in the permitted context."
      end

      if draft_text
        # Editing a draft is not answering the latest incoming message.
        # Rank against the author's actual text, without unrelated fallbacks.
        terms = ContextRelevanceV2.terms(checked.text)
        priority = safe.map { |item| [item, ContextRelevanceV2.score(item[:text], terms: terms)] }
          .select { |_item, score| score.positive? }
          .sort_by { |item, score| [-score, -item[:at].to_f, -item[:id]] }
          .map { |item, _score| [item, "draft_keyword_match"] }
      else
        # Keep latest incoming request and adjacent turns; rank older excerpts
        # by meaningful Unicode word overlap with this turn and author note.
        anchors = (safe.first(RECENT_ANCHORS) + [latest_incoming]).uniq { |item| item[:id] }
        # The actual incoming question and an explicit user note outrank
        # repetitive adjacent chatter. Adjacent turns enrich the topic ONLY
        # if the question itself has too few meaningful terms.
        terms = ContextRelevanceV2.terms([note, latest_incoming[:text]].join(" "))
        if terms.size < 2
          terms = ContextRelevanceV2.terms([
            note, latest_incoming[:text],
            *safe.first(RECENT_ANCHORS).map { |item| item[:text] }
          ].join(" "))
        end
        anchor_ids = anchors.map { |item| item[:id] }
        historical = safe.reject { |item| anchor_ids.include?(item[:id]) }
          .map { |item| [item, ContextRelevanceV2.score(item[:text], terms: terms)] }
          .select { |_item, score| score.positive? }
          .sort_by { |item, score| [-score, -item[:at].to_f, -item[:id]] }
          .first(HISTORICAL_HITS).map(&:first)

        selected_ids = (anchors + historical).map { |item| item[:id] }
        remaining = safe.reject { |item| selected_ids.include?(item[:id]) }
        latest_id = latest_incoming[:id]
        # Explain the retrieval algorithm, not whether a claim is factually true.
        priority = (
          anchors.map { |item| [item, item[:id] == latest_id ? "latest_incoming" : "recent_turn"] } +
          historical.map { |item| [item, "keyword_match"] } +
          remaining.map { |item| [item, "context_fallback"] }
        ).uniq { |item, _reason| item[:id] }

      end

      used = 0
      rows = []
      selection_reasons = {}
      priority.each do |item, reason|
        break if rows.size >= MAX_MESSAGES || used >= MAX_CONTEXT_CHARS
        remaining_chars = MAX_CONTEXT_CHARS - used
        content = item[:text][0, [MAX_MESSAGE_CHARS, remaining_chars].min]
        next if content.empty?
        speaker = item[:user_id] == actor.id ? "you" :
          "participant_#{member_ids.index(item[:user_id]) + 1}"
        rows << Row.new(message_id: item[:id], speaker: speaker,
          text: content.freeze, truncated: content.length < item[:text].length).freeze
        selection_reasons[item[:id]] = reason
        used += content.length
      end
      time_by_id = safe.to_h { |item| [item[:id], item[:at]] }
      rows.sort_by! { |row| [time_by_id.fetch(row.message_id), row.message_id] }

      # "Omitted" means omitted among scanned candidates, NOT full history.
      Bundle.new(version: VERSION, room_id: room.id, actor_id: actor.id,
        rows: rows.freeze, source_ids: rows.map(&:message_id).freeze,
        characters: used, omitted: candidates.size - rows.size,
        retrieval_version: RETRIEVAL_VERSION,
        scanned_messages: candidates.size,
        selection_reasons: selection_reasons.freeze).freeze
    end
  end
end
