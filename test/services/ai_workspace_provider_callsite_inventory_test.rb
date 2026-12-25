require "test_helper"

# A review tripwire, not a runtime sandbox or a proof against dynamic Ruby.
# Scan checked-out runtime/operational source at the exact CI SHA, including
# non-HTTP callers, instead of relying on default-branch GitHub search.
class AiWorkspaceProviderCallsiteInventoryTest < ActiveSupport::TestCase
  test "known direct xAI construction transport and dispatch remain in reviewed boundaries" do
    services = %w[
      app/services/ai_workspace/manual_draft_generation.rb
      app/services/ai_workspace/answer_generation.rb
      app/services/ai_workspace/context_reply_generation.rb
      app/services/ai_workspace/context_task_generation.rb
    ]
    live_dispatch = "app/services/ai_workspace/dialogue_live_dispatch.rb"
    adapter = "app/services/ai_workspace/providers/xai_responses.rb"
    profile_verifier = "app/services/ai_workspace/xai_account_profile_verifier.rb"
    patterns = {
      construction: [/\bXaiResponses\s*\.\s*new\b/, services + [live_dispatch]],
      dispatch: [/\.\s*generate_(?:reply|context_task|contextual_draft|compiled)!\s*\(|\.\s*generate!\s*\(prepared\)/, services],
      live_dispatch: [/\.\s*generate_live_dialogue_wire!\s*\(/, [live_dispatch]],
      endpoint: [/api\.x\.ai/i, [adapter, profile_verifier]]
    }
    seen = Hash.new { |hash, key| hash[key] = [] }
    paths = Dir.glob(Rails.root.join("{app,lib,config,script,bin}/**/*").to_s).sort
    paths.each do |absolute|
      next unless File.file?(absolute)
      relative = Pathname.new(absolute).relative_path_from(Rails.root).to_s
      next unless %w[.rb .rake .sh .js .erb .yml .yaml].include?(File.extname(relative)) ||
        (relative.start_with?("bin/") && File.extname(relative).empty?)
      source = File.read(absolute, encoding: "UTF-8")
      patterns.each do |kind, (pattern, allowed)|
        next unless source.match?(pattern)
        assert_includes allowed, relative, "Unreviewed #{kind} in #{relative}"
        seen[kind] << relative
      end
    end
    assert_equal (services + [live_dispatch]).sort, seen.fetch(:construction).sort
    assert_equal services.sort, seen.fetch(:dispatch).sort
    assert_equal [live_dispatch], seen.fetch(:live_dispatch)
    assert_equal [adapter, profile_verifier].sort, seen.fetch(:endpoint).sort
    profile_source = File.read(Rails.root.join(profile_verifier), encoding: "UTF-8")
    assert_match(/Net::HTTP::Get\.new/, profile_source)
    %w[/v1/api-key /v1/me /v1/language-models].each { |path| assert_includes profile_source, path }
    refute_includes profile_source, "/v1/responses"
    refute_match(/Net::HTTP::Post/, profile_source)
    assert_equal false, AiWorkspace::Gateway.configured?
    assert_raises(AiWorkspace::Gateway::ProviderUnavailable) { AiWorkspace::Gateway.generate! }
  end
end
