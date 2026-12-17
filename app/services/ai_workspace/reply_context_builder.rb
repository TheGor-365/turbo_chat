# frozen_string_literal: true

require "json"
require "openssl"

module AiWorkspace
  # C1/T5: paged, deterministic retrieval across eligible text history.
  # The provider envelope remains bounded; scanning is not transmission,
  # factual verification, or a claim of complete semantic coverage.
  class ReplyContextBuilder
    VERSION = 1 # Provider input contract unchanged.
    RETRIEVAL_VERSION = 7
    CANDIDATE_BATCH_SIZE = 240
    RECENT_ANCHORS = 3
    HISTORICAL_HITS = 3
    MAX_MESSAGES = 16
    OVERFLOW_MESSAGES = 9
    MAX_CONTEXT_CHARS = 2_400
    MAX_MESSAGE_CHARS = MAX_CONTEXT_CHARS
    INITIAL_EXCERPT_CHARS = 420

    Row = Struct.new(:message_id, :speaker, :text, :truncated,
      :source_characters, :source_spans, :source_version, keyword_init: true)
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
      ActiveRecord::Base.uncached do
        build_uncached(room: room, actor: actor, hint: hint, draft_text: draft_text)
      end
    end

    # Explicit historical selection is a separate preparation path, not an
    # enlargement of automatic retrieval. Every requested ID must survive
    # current authorization and whole-body DLP; never substitute other rows.
    # Only the selected rows are scanned. No provider, budget or Send.
    def build_selected(room:, actor:, selected_ids:, hint: nil)
      select_exact(room: room, actor: actor, selected_ids: selected_ids, hint: hint, require_incoming: true)
    end

    # Editing an unsent draft does not require a reply target. Own history
    # still requires the author's individual grant; no new access path.
    def build_selected_for_draft(room:, actor:, selected_ids:, draft_text:)
      checked = Preprocessors::Text.call(draft_text)
      raise Errors::InvalidSelection, "Sensitive draft data." if checked.warnings.any?
      select_exact(room: room, actor: actor, selected_ids: selected_ids, hint: nil,
        require_incoming: false, draft_terms: ContextRelevanceV2.terms(checked.text))
    end

    private

    def select_exact(room:, actor:, selected_ids:, hint:, require_incoming:, draft_terms: nil)
      unless selected_ids.is_a?(Array) &&
          selected_ids.size.between?(1, MAX_MESSAGES) &&
          selected_ids.all? { |id| id.instance_of?(Integer) && id.positive? } &&
          selected_ids.uniq == selected_ids
        raise Errors::InvalidSelection, "Invalid historical source selection."
      end
      ActiveRecord::Base.uncached do
        build_selected_uncached(room: room, actor: actor, selected_ids: selected_ids, hint: hint,
          require_incoming: require_incoming, draft_terms: draft_terms)
      end
    end

    def build_selected_uncached(room:, actor:, selected_ids:, hint:, require_incoming:, draft_terms:)
      @access.authorize!(room: room, actor: actor)
      member_ids = room.participants.distinct.pluck(:user_id).sort
      raise Errors::Unauthorized unless member_ids.include?(actor.id)
      grants = @author_policy.fingerprint(room: room, actor: actor)
      allowed_ids = member_ids & @author_policy.resolve(room: room, actor: actor).allowed_author_ids
      note = ContextReplyPromptV1.validate_hint!(hint)
      scope = room.messages.where(id: selected_ids, user_id: allowed_ids)
        .where("NULLIF(BTRIM(messages.body), '') IS NOT NULL")
      read = lambda do
        items = []
        each_safe_candidate(scope, room, actor, grants) { |item| items << item }
        unless items.map { |item| item[:id] }.sort == selected_ids.sort
          raise Errors::InvalidSelection, "Historical sources unavailable or changed."
        end
        items.sort_by { |item| [item[:at], item[:id]] }
      end
      items = read.call
      if require_incoming && items.none? { |item| item[:user_id] != actor.id }
        raise Errors::InvalidSelection, "Select at least one incoming message."
      end
      # Give each explicitly selected source a share of the unchanged local
      # budget before redistributing space. Never silently drop a selected ID.
      priority = items.map { |item| [item, "explicit_history_selection"] }
      packed = ContextTextPacking.pack(priority: priority, max_rows: MAX_MESSAGES,
        max_chars: MAX_CONTEXT_CHARS, initial_chars: MAX_CONTEXT_CHARS / items.size,
        terms: draft_terms || ContextRelevanceV2.terms(note))
      reasons = {}
      rows = packed.map do |item, reason, excerpt|
        reasons[item[:id]] = reason
        speaker = item[:user_id] == actor.id ? "you" :
          "participant_#{member_ids.index(item[:user_id]) + 1}"
        Row.new(message_id: item[:id], speaker: speaker, text: excerpt.text,
          truncated: excerpt.truncated, source_characters: excerpt.source_characters,
          source_spans: excerpt.source_spans, source_version: source_version(room, item)).freeze
      end
      unless rows.map(&:message_id).sort == selected_ids.sort && read.call == items
        raise Errors::InvalidSelection, "Historical sources changed during preparation."
      end
      check_grants!(room, actor, grants)
      Bundle.new(version: VERSION, room_id: room.id, actor_id: actor.id,
        rows: rows.freeze, source_ids: rows.map(&:message_id).freeze,
        characters: rows.sum { |row| row.text.length }, omitted: 0,
        retrieval_version: RETRIEVAL_VERSION, scanned_messages: items.size,
        selection_reasons: reasons.freeze).freeze
    end

    def build_uncached(room:, actor:, hint:, draft_text:)
      @access.authorize!(room: room, actor: actor)
      member_ids = room.participants.distinct.pluck(:user_id).sort
      raise Errors::Unauthorized, "Conversation unavailable." unless member_ids.include?(actor.id)

      # Defense in depth: retain the legacy gate until downstream receipt and
      # provider authorization are migrated, but restrict retrieval independently.
      grant_fingerprint = @author_policy.fingerprint(room: room, actor: actor)
      permitted = @author_policy.resolve(room: room, actor: actor)
      allowed_author_ids = member_ids & permitted.allowed_author_ids
      note = ContextReplyPromptV1.validate_hint!(hint)
      if draft_text
        checked = Preprocessors::Text.call(draft_text)
        raise Errors::InvalidSelection, "Sensitive draft data." if checked.warnings.any?
      end
      # Only room-local bodies belonging to currently granted authors are
      # read. Fix a high-water mark for this scan; page by chronological
      # tuple, not OFFSET, and never accumulate all historical bodies.
      scope = room.messages.where(user_id: allowed_author_ids)
        .where("NULLIF(BTRIM(messages.body), '') IS NOT NULL")
      watermark = scope.maximum(:id).to_i
      scope = scope.where("messages.id <= ?", watermark)
      scan = ->(&block) { each_safe_candidate(scope, room, actor, grant_fingerprint, &block) }

      ranked = []
      if draft_text
        terms = ContextRelevanceV2.terms(checked.text)
        matching = 0
        scanned = scan.call do |item|
          matching += 1 if retain_ranked!(ranked, item, terms, MAX_MESSAGES)
        end
        complete_set = matching <= MAX_MESSAGES &&
          ranked.sum { |item, _score| item[:text].length } <= MAX_CONTEXT_CHARS
        ranked = ranked.first(OVERFLOW_MESSAGES) unless complete_set
        priority = ranked.map { |item, _score| [item, "draft_keyword_match"] }
      else
        # First locate safe recent anchors, including the newest permitted
        # incoming text even if hundreds of own messages follow it.
        recent = []
        latest_incoming = nil
        scan.call do |item|
          recent << item if recent.size < RECENT_ANCHORS
          latest_incoming ||= item if item[:user_id] != actor.id
          break if recent.size == RECENT_ANCHORS && latest_incoming
        end
        raise Errors::InvalidSelection, "No usable incoming message in the permitted context." unless latest_incoming

        anchors = (recent + [latest_incoming]).uniq { |item| item[:id] }
        anchor_ids = anchors.map { |item| item[:id] }
        terms = ContextRelevanceV2.terms([note, latest_incoming[:text]].join(" "))
        if terms.size < 2
          terms = ContextRelevanceV2.terms([note, latest_incoming[:text], *recent.map { |item| item[:text] }].join(" "))
        end
        fallback = []
        safe_count = 0
        observed_recent = []
        observed_incoming = nil
        scanned = scan.call do |item|
          observed_recent << item if observed_recent.size < RECENT_ANCHORS
          observed_incoming ||= item if item[:user_id] != actor.id
          safe_count += 1
          fallback << item if fallback.size < MAX_MESSAGES
          retain_ranked!(ranked, item, terms, HISTORICAL_HITS) unless anchor_ids.include?(item[:id])
        end
        unless observed_recent == recent && observed_incoming == latest_incoming
          raise Errors::InvalidSelection, "Conversation anchors changed during retrieval."
        end
        complete_set = safe_count <= MAX_MESSAGES &&
          fallback.sum { |item| item[:text].length } <= MAX_CONTEXT_CHARS
        fallback = fallback.first(OVERFLOW_MESSAGES) unless complete_set
        historical = ranked.map(&:first)
        selected_ids = (anchors + historical).map { |item| item[:id] }
        priority = (
          anchors.map { |item| [item, item[:id] == latest_incoming[:id] ? "latest_incoming" : "recent_turn"] } +
          historical.map { |item| [item, "keyword_match"] } +
          fallback.reject { |item| selected_ids.include?(item[:id]) }.map { |item| [item, "context_fallback"] }
        ).uniq { |item, _reason| item[:id] }
      end
      check_grants!(room, actor, grant_fingerprint)

      # Keep source priority and cardinality; allocate remaining space to
      # complete text before creating explicit, source-backed gaps.
      row_limit = complete_set ? MAX_MESSAGES : OVERFLOW_MESSAGES
      packed = ContextTextPacking.pack(priority: priority, max_rows: row_limit,
        max_chars: MAX_CONTEXT_CHARS, initial_chars: INITIAL_EXCERPT_CHARS, terms: terms)
      selection_reasons = {}
      rows = packed.map do |item, reason, excerpt|
        speaker = item[:user_id] == actor.id ? "you" :
          "participant_#{member_ids.index(item[:user_id]) + 1}"
        selection_reasons[item[:id]] = reason
        Row.new(message_id: item[:id], speaker: speaker, text: excerpt.text,
          truncated: excerpt.truncated, source_characters: excerpt.source_characters,
          source_spans: excerpt.source_spans, source_version: source_version(room, item)).freeze
      end
      used = rows.sum { |row| row.text.length }
      time_by_id = priority.to_h { |item, _reason| [item[:id], item[:at]] }
      rows.sort_by! { |row| [time_by_id.fetch(row.message_id), row.message_id] }

      # Scanned counts authorized nonblank text candidates, including DLP
      # exclusions. It excludes withheld/departed/nontext history and does
      # not imply that all scanned content entered the provider request.
      Bundle.new(version: VERSION, room_id: room.id, actor_id: actor.id,
        rows: rows.freeze, source_ids: rows.map(&:message_id).freeze,
        characters: used, omitted: scanned - rows.size,
        retrieval_version: RETRIEVAL_VERSION,
        scanned_messages: scanned,
        selection_reasons: selection_reasons.freeze).freeze
    end

    def check_grants!(room, actor, fingerprint)
      @access.authorize!(room: room.reload, actor: actor)
      unless @author_policy.fingerprint(room: room, actor: actor) == fingerprint
        raise Errors::InvalidSelection, "Context permissions changed during retrieval."
      end
    end

    def each_safe_candidate(scope, room, actor, grant_fingerprint)
      cursor = nil
      scanned = 0
      loop do
        check_grants!(room, actor, grant_fingerprint)
        page = scope.reorder(created_at: :desc, id: :desc)
        if cursor
          page = page.where("(messages.created_at, messages.id) < (?, ?)", cursor[0], cursor[1])
        end
        records = page.limit(CANDIDATE_BATCH_SIZE)
          .select(:id, :user_id, :body, :created_at, :updated_at).to_a
        break if records.empty?
        scanned += records.size
        records.each do |message|
          begin
            normalized = Preprocessors::Text.call(message.body)
            next if normalized.warnings.any?
            original = normalized.text.strip
            next if original.empty?
          rescue Errors::InvalidSelection
            next
          end
          # DLP runs on the whole message before scoring or truncating.
          yield({id: message.id, user_id: message.user_id,
            at: message.created_at, updated_at: message.updated_at,
            normalized_text: normalized.text, text: original.freeze}.freeze)
        end
        cursor = [records.last.created_at, records.last.id]
        break if records.size < CANDIDATE_BATCH_SIZE
      end
      scanned
    end

    # Private, keyed version of the whole normalized source, including text
    # outside transmitted ranges. Never serialize this value into the prompt.
    def source_version(room, item)
      OpenSSL::HMAC.hexdigest("SHA256",
        Rails.application.key_generator.generate_key("ai-context-source-version-v1", 32),
        JSON.generate([room.id, item[:id], item[:user_id],
          item[:updated_at].utc.iso8601(6), item[:normalized_text]])).freeze
    end

    def retain_ranked!(ranked, item, terms, limit)
      score = ContextRelevanceV2.score(item[:text], terms: terms)
      return unless score.positive?
      ranked << [item, score]
      ranked.sort_by! { |candidate, rank| [-rank, -candidate[:at].to_f, -candidate[:id]] }
      ranked.pop while ranked.size > limit
      true
    end
  end
end
