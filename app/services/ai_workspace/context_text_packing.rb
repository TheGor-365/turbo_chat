# frozen_string_literal: true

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

    def self.pack(priority:, max_rows:, max_chars:, initial_chars:)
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
        [item, reason, excerpt(item.fetch(:text), amount)].freeze
      end.freeze
    end

    # Ranges are half-open character offsets in normalized/trimmed source
    # text, not byte offsets in the original DB encoding.
    def self.excerpt(source, amount)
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
        spans = [[0, head].freeze, [length - tail, length].freeze].freeze
        text = source[0, head] + GAP + source[length - tail, tail]
      end
      Excerpt.new(text: text.freeze, truncated: length > amount,
        source_characters: length, source_spans: spans).freeze
    end
    private_class_method :excerpt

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
