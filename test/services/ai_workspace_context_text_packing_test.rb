require "test_helper"

class AiWorkspaceContextTextPackingTest < ActiveSupport::TestCase
  def pack(texts, max_chars:, initial_chars: 12)
    AiWorkspace::ContextTextPacking.pack(
      priority: texts.each_with_index.map { |text, i| [{id: i + 1, text: text}, "test"] },
      max_rows: texts.size, max_chars: max_chars, initial_chars: initial_chars)
      .map(&:last)
  end

  test "unused capacity completes higher priority text while keeping other sources" do
    texts = ["Проверить Rails checkout до согласования.", "Не согласовано."]
    result = pack(texts, max_chars: texts.sum(&:length))
    assert_equal texts, result.map(&:text)
    assert result.none?(&:truncated)
    assert_equal texts.map { |text| [[0, text.length]] }, result.map(&:source_spans)
  end

  test "gap preserves Unicode ranges and cannot exceed aggregate capacity" do
    text = "Проверить 🧪 Rails. " + ("ստուգում " * 10) + " Деплой НЕ одобрен."
    a, b = pack([text, "Scope pending."], max_chars: 50)
    assert a.truncated
    assert_equal 50, a.text.length + b.text.length
    assert_equal text.length, a.source_characters
    assert_equal text[a.source_spans.first[0]...a.source_spans.first[1]] +
      AiWorkspace::ContextTextPacking::GAP +
      text[a.source_spans.last[0]...a.source_spans.last[1]], a.text
    assert a.text.valid_encoding?
    assert_equal [a,b], pack([text, "Scope pending."], max_chars: 50)
  end

  test "very small final allocation remains explicit truncated range" do
    a, b = pack(["first source", "second source"], max_chars: 14)
    assert_equal "first source", a.text
    assert_equal "se", b.text
    assert b.truncated
    assert_equal [[0, 2]], b.source_spans
    assert_equal 14, a.text.length + b.text.length
  end
end
