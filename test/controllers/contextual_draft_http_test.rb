require "test_helper"
require "minitest/mock"
require "tmpdir"

class ContextualDraftHttpTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @grant = AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob)
    @grant.grant!
    @source = @room.messages.create!(user: @bob, body: "Orders quantity filtering requires investigation.")
    @draft = "orders quantity filtering review."
    sign_in @alice
  end

  def preview(text = @draft)
    post room_ai_generation_input_preview_path(@room), params: {
      preview: {mode: "beautify", contextual: true, draft_text: text, preset_id: "polish_clarity"}
    }, as: :json
    assert_response :success
    response.parsed_body
  end

  def generate(plan, text = @draft, **overrides)
    post generate_room_ai_draft_path(@room), params: {
      draft: {text: text, preset_id: "polish_clarity", consent: "1",
        request_id: plan.fetch("prepared_request_id"),
        prepared_review_token: plan.fetch("prepared_review_token"),
        context_token: plan.fetch("context_token")}.merge(overrides)
    }, as: :json
  end

  def with_fake_transport
    Dir.mktmpdir("contextual_http") do |dir|
      path = File.join(dir, "ledger.json")
      calls = []
      fake = Object.new
      fake.define_singleton_method(:generate_contextual_draft!) do |prepared, bundle:, room_id:, actor_id:|
        calls << [prepared.rows.first.text, bundle.source_ids, room_id, actor_id]
        AiWorkspace::Providers::XaiResponses::Result.new(
          text: "Review the orders quantity filtering.", model: "grok-4.3", cost_in_usd_ticks: 500_000)
      end
      service = AiWorkspace::ManualDraftGeneration.new(
        ledger: AiWorkspace::LocalBudgetLedger.new(path: path), provider_factory: ->(_key) { fake })
      AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
        AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
          AiWorkspace::ManualDraftGeneration.stub(:new, -> { service }) do
            ENV.stub(:fetch, "xai-test-only-no-network") do
              yield calls, path
            end
          end
        end
      end
    end
  end

  test "free preview and explicit generation preserve authorized source IDs and signed origin" do
    with_fake_transport do |calls, path|
      assert_no_difference "Message.count" do
        plan = preview
        assert_equal "ready", plan.fetch("context_status")
        assert_equal [@source.id], plan.fetch("source_ids")
        assert_equal false, plan.fetch("provider_called")
        assert_equal false, plan.fetch("budget_reserved")
        assert_empty calls
        assert_not File.exist?(path)
        generate(plan, prepared_review_token: nil)
        assert_response :unprocessable_entity
        assert_empty calls
        assert_not File.exist?(path)
        generate(plan)
        assert_response :success
        result = response.parsed_body
        assert_equal "changed", result.fetch("outcome")
        assert_equal [@source.id], result.fetch("source_ids")
        assert_equal "0.000050", result.fetch("cost_usd")
        details = result.fetch("generation_details")
        assert_equal "contextual_draft", details.fetch("mode")
        assert_equal 1, details.fetch("source_count")
        assert_equal ["M#{@source.id}"], details.fetch("source_refs")
        assert_not_includes details.to_json, @source.body
        assert_equal "contextual_draft_edit", AiWorkspace::DraftProvenance.verified_workflow(
          token: result.fetch("provenance_token"), actor: @alice, room: @room, source_text: result.fetch("text"))
        assert_equal [[@draft, [@source.id], @room.id, @alice.id]], calls
      end
    end
  end

  test "changed draft and revoked consent reject preview token before provider or budget" do
    with_fake_transport do |calls, path|
      plan = preview
      generate(plan, @draft + " Revised.")
      assert_response :unprocessable_entity
      @grant.revoke!
      generate(plan)
      assert_response :unprocessable_entity
      assert_empty calls
      assert_not File.exist?(path)
      assert_equal 1, @room.messages.count
    end
  end

  test "malformed contextual intent cannot fall back to own draft generation" do
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:new, -> { flunk "Generation must not be reached" }) do
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          # Well-formed review field cannot mask malformed context intent.
          plan = {"prepared_request_id" => SecureRandom.uuid,
            "prepared_review_token" => "invalid-review", "context_token" => nil}
          generate(plan, context_token: {unexpected: "token"})
          assert_response :unprocessable_entity
          generate(plan, context_token: ["token"])
          assert_response :unprocessable_entity
        end
      end
    end
  end

  test "no relevant authorized context returns no token and incurs no spending" do
    with_fake_transport do |calls, path|
      plan = preview("Astronomy telescope.")
      assert_equal "no_relevant_context", plan.fetch("context_status")
      assert_nil plan.fetch("context_token")
      assert_empty plan.fetch("source_ids")
      assert_empty calls
      assert_not File.exist?(path)
    end
  end
end
