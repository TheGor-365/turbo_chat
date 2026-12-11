require "test_helper"

class AiWorkspaceContextRelevanceTailTest < ActiveSupport::TestCase
  test "technical term beyond the first 180 words participates in lexical relevance" do
    text = ("pending review " * 190) + " PostgreSQL constraint"
    assert_operator text.length, :<, AiWorkspace::Preprocessors::Text::MAX_CHARACTERS
    assert_equal 2, AiWorkspace::ContextRelevanceV2.score(text,
      terms: AiWorkspace::ContextRelevanceV2.terms("PostgreSQL constraint"))
  end
end
