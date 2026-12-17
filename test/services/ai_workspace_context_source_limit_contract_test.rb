require "test_helper"

class AiWorkspaceContextSourceLimitContractTest < ActiveSupport::TestCase
  test "browser limits and source link limits match the server transport shape" do
    builder = AiWorkspace::ReplyContextBuilder
    source = Rails.root.join("app/javascript/lib/context_source_limits.js").read
    assert_includes source, "MAX_CONTEXT_SOURCES = #{builder::MAX_MESSAGES}"
    assert_includes source, "MAX_CONTEXT_CHARS = #{builder::MAX_CONTEXT_CHARS}"
    assert_equal builder::MAX_MESSAGES, AiWorkspace::SourceLinks::MAX_SOURCES
    assert_equal 2_400, builder::MAX_CONTEXT_CHARS
  end
end
