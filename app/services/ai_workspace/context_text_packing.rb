# frozen_string_literal: true

require "set"

module AiWorkspace
  # Pure allocation over already authorized, normalized, DLP-checked sources.
  # Does not grant access, sign, reserve or dispatch. Character capacity is
  # a local text constraint, not a provider token count or a billing bound.
  class ContextTextPacking
    GAP = "\n[…]\n".freeze
    GAP_RULE = "A truncated excerpt contains only the supplied source ranges. " \
      "The […] marker denotes omitted content, not a quotation or a transition. " \
      "Never infer what the omitted content says or join separated fragments into a new fact. " \
      "If the available text is insufficient, ask for clarification.".freeze
    Excerpt = Struct.new(:text, :truncated, :source_characters, :source_spans, keyword_init: true)

    def self.pack(priority:, max_rows:, max_chars:, initial_chars:, terms: [])
      remaining = max_chars
      allocations = []
      priority.first(max_rows).each do |item, reason|
        break if remaining <= 0
        length = item.fetch(:text).length
        next if length.zero?
        amount = [initial_chars, length, remaining].min
        allocations << [item, reason, amount]
        remaining -= amount
      end
      # Spend unused local text capacity on the selected sources in rank
      # order. Do not starve the earlier source set or silently change it.
      allocations.each do |entry|
        break if remaining.zero?
        extra = [entry.first.fetch(:text).length - entry.last, remaining].min
        entry[2] += extra
        remaining -= extra
      end
      allocations.map do |item, reason, amount|
        [item, reason, excerpt(item.fetch(:text), amount, terms)].freeze
      end.freeze
    end

    # Ranges are half-open character offsets in normalized/trimmed source
    # text, not byte offsets in the original DB encoding.
    def self.excerpt(source, amount, terms)
      length = source.length
      if length <= amount
        spans = [[0, length].freeze].freeze
        text = source
      elsif amount <= GAP.length + 1
        spans = [[0, amount].freeze].freeze
        text = source[0, amount]
      else
        head = (amount - GAP.length + 1) / 2
        tail = amount - GAP.length - head
        baseline = [[0, head], [length - tail, length]]
        spans = relevant_spans(source, amount, baseline, terms).map(&:freeze).freeze
        text = spans.map { |first, last| source[first...last] }.join(GAP)
      end
      Excerpt.new(text: text.freeze, truncated: length > amount,
        source_characters: length, source_spans: spans).freeze
    end
    private_class_method :excerpt

    # Add one bounded internal window only if it brings new exact query
    # terms AND retains all exact matches from the head/tail baseline.
    # Keep both ends, so a hit in the middle cannot silently replace the
    # entire introduction or conclusion. This is lexical evidence selection,
    # not a guarantee of preserving every fact, negation or sentence.
    MIN_THREE_SPAN_CHARS = 120
    def self.relevant_spans(source, amount, baseline, terms)
      return baseline if terms.empty? || amount < MIN_THREE_SPAN_CHARS

      requested = terms.to_set
      matches = []
      # Match on the original string so Unicode case folding cannot change
      # the normalized-source coordinate system. Only complete words count.
      source.scan(ContextRelevanceV2::WORD) do
        match = Regexp.last_match
        word = match[0].downcase
        matches << [word, match.begin(0), match.end(0)] if requested.include?(word)
      end
      baseline_terms = covered_terms(matches, baseline)
      missing = requested - baseline_terms
      return baseline if missing.empty?

      available = amount - 2 * GAP.length
      head = available / 4
      tail = available / 4
      middle = available - head - tail
      tail_start = source.length - tail
      low = head + 1
      high = tail_start - middle - 1
      return baseline if high < low

      best = baseline
      best_score = baseline_terms.size
      # Stable chronological traversal resolves equal scores. Bound all
      # work by the preprocessed source length and existing term ceiling.
      starts = matches.filter_map do |word, first, last|
        next unless missing.include?(word)
        (first + (last - first) / 2 - middle / 2).clamp(low, high)
      end.uniq.sort
      starts.each do |start|
        candidate = [[0, head], [start, start + middle], [tail_start, source.length]]
        covered = covered_terms(matches, candidate)
        next unless baseline_terms.subset?(covered) && covered.size > best_score
        best = candidate
        best_score = covered.size
      end
      best
    end
    private_class_method :relevant_spans

    def self.covered_terms(matches, spans)
      matches.each_with_object(Set.new) do |(word, first, last), covered|
        covered.add(word) if spans.any? { |left, right| first >= left && last <= right }
      end
    end
    private_class_method :covered_terms

    # Existing complete-source payloads remain unchanged. Old synthetic
    # fixtures may lack offsets; real builder rows always carry ranges.
    def self.metadata(row)
      return {} unless row.truncated
      result = { truncated: true }
      if row.source_spans && row.source_characters
        result[:source_spans] = row.source_spans
        result[:source_characters] = row.source_characters
      end
      result
    end
  end
end
