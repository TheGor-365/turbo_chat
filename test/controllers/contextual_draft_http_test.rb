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
  test "explicit knowledge only preview and mocked dispatch revalidate exact receipt at Send" do
    service = AiWorkspace::KnowledgeAssets.new
    asset = service.create!(room: @room, actor: @bob,
      text: "Catalogue availability is provisional. No price or delivery date approved.")
    asset = service.share!(room: @room, actor: @bob, id: asset.id,
      expected_revision: asset.lock_version, confirmed: true)
    calls = []
    fake = Object.new
    fake.define_singleton_method(:generate_contextual_draft!) do |prepared, bundle:, room_id:, actor_id:, knowledge:|
      transport = AiWorkspace::Providers::XaiResponses.compile_contextual_draft(prepared,
        bundle: bundle, room_id: room_id, actor_id: actor_id, knowledge: knowledge)
      calls << JSON.parse(JSON.parse(transport.fetch(:body)).fetch("input").last.fetch("content"))
      AiWorkspace::Providers::XaiResponses::Result.new(
        text: "Please confirm the catalogue availability.", model: "grok-4.3", cost_in_usd_ticks: 500_000)
    end
    generation = AiWorkspace::ManualDraftGeneration.new(provider_factory: ->(_key) { fake })
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
        AiWorkspace::ManualDraftGeneration.stub(:new, -> { generation }) do
          ENV.stub(:fetch, "xai-test-only-no-network") do
            text = "catalogue availability confirm."
            plan = nil
            assert_no_difference ["Message.count", "AiUsageReservation.count"] do
              post room_ai_generation_input_preview_path(@room), params: {preview: {
                mode: "beautify", contextual: true, draft_text: text, preset_id: "polish_clarity",
                knowledge_ids: [asset.id]
              }}, as: :json
              assert_response :success
              plan = response.parsed_body
              assert_equal "ready", plan.fetch("context_status")
              assert_empty plan.fetch("source_ids")
              assert_equal [asset.id], plan.fetch("knowledge_ids")
              assert_equal asset.body, plan.fetch("knowledge_sources").sole.fetch("text")
              assert_empty calls
              generate(plan, text)
              assert_response :unprocessable_entity
              assert_empty calls
            end
            assert_difference "AiUsageReservation.count", 1 do
              assert_no_difference "Message.count" do
                generate(plan, text, knowledge_ids: [asset.id])
                assert_response :success
              end
            end
            result = response.parsed_body
            assert_equal ["K#{asset.id}"], result.dig("generation_details", "knowledge_refs")
            assert_empty result.fetch("source_ids")
            assert_equal asset.body, calls.sole.fetch("knowledge_sources").sole.fetch("text")
            assert_empty calls.sole.fetch("excerpts")
            assert_equal "settled", AiUsageReservation.sole.state
            proof = {token: result.fetch("provenance_token"), actor: @alice, room: @room,
              source_text: result.fetch("text")}
            assert AiWorkspace::DraftProvenance.valid?(**proof)
            assert_not_includes response.body, asset.body
            service.revoke!(room: @room, actor: @bob, id: asset.id, expected_revision: asset.lock_version)
            refute AiWorkspace::DraftProvenance.valid?(**proof)
            assert_no_difference "Message.count" do
              post room_messages_path(@room), params: {message: {
                body: "Never silently send fallback", send_variant: "ai", ai_body: result.fetch("text"),
                ai_source: result.fetch("text"), ai_proof: result.fetch("provenance_token")
              }}, headers: {"Accept" => "text/vnd.turbo-stream.html"}
              assert_response :unprocessable_entity
            end
          end
        end
      end
    end
  end

  test "exact old draft history binds free preview dispatch and Send without automatic fallback" do
    older = @room.messages.create!(user: @bob, body: "Staging only; production release is excluded.",
      created_at: 2.days.ago)
    with_fake_transport do |calls, path|
      assert_no_difference "Message.count" do
        post room_ai_generation_input_preview_path(@room), params: {preview: {
          mode: "beautify", contextual: true, draft_text: @draft, preset_id: "polish_clarity",
          selected_ids: [older.id]
        }}, as: :json
        assert_response :success
        plan = response.parsed_body
        assert_equal [older.id], plan.fetch("selected_ids")
        assert_equal [older.id], plan.fetch("source_ids")
        assert_equal older.body, plan.fetch("sources").sole.fetch("text")
        assert_not_includes response.body, @source.body
        assert_empty calls
        assert_not File.exist?(path)
        generate(plan)
        assert_response :unprocessable_entity
        assert_empty calls
        assert_not File.exist?(path)
        generate(plan, selected_ids: [older.id])
        assert_response :success
        result = response.parsed_body
        assert_equal [older.id], result.fetch("source_ids")
        assert_equal [[@draft, [older.id], @room.id, @alice.id]], calls
        proof = {token: result.fetch("provenance_token"), actor: @alice, room: @room,
          source_text: result.fetch("text")}
        assert AiWorkspace::DraftProvenance.valid?(**proof)
        older.update!(body: "Staging only; release decision pending.")
        refute AiWorkspace::DraftProvenance.valid?(**proof)
      end
    end
  end

  test "raw selected history is rejected outside contextual edit or with malformed ids" do
    with_fake_transport do |calls, path|
      base = {mode: "beautify", draft_text: @draft, preset_id: "polish_clarity"}
      [base.merge(selected_ids: [@source.id]),
        base.merge(contextual: true, selected_ids: []),
        base.merge(contextual: true, selected_ids: [@source.id.to_s]),
        base.merge(contextual: true, selected_ids: [@source.id, @source.id]),
        base.merge(contextual: true, selected_ids: nil)].each do |input|
        post room_ai_generation_input_preview_path(@room), params: {preview: input}, as: :json
        assert_response :unprocessable_entity
      end
      assert_empty calls
      assert_not File.exist?(path)
    end
  end

  test "explicit room instruction revision binds contextual preview transport and Send without copying instructions into receipt" do
    instruction = @room.ai_instruction_revisions.create!(editor: @alice, revision_number: 1,
      content: "Purpose: clarify staging scope. Preserve pending approval and do not propose a fee.")
    calls = []
    fake = Object.new
    fake.define_singleton_method(:generate_contextual_draft!) do |prepared, bundle:, room_id:, actor_id:, room_instruction:|
      transport = AiWorkspace::Providers::XaiResponses.compile_contextual_draft(prepared,
        bundle: bundle, room_id: room_id, actor_id: actor_id, room_instruction: room_instruction)
      calls << [JSON.parse(transport.fetch(:body)), transport.fetch(:request_metadata)]
      AiWorkspace::Providers::XaiResponses::Result.new(text: "Please confirm the staging scope.",
        model: "grok-4.3", cost_in_usd_ticks: 500_000)
    end
    generation = AiWorkspace::ManualDraftGeneration.new(provider_factory: ->(_key) { fake })
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
        AiWorkspace::ManualDraftGeneration.stub(:new, -> { generation }) do
          ENV.stub(:fetch, "xai-test-only-no-network") do
            text = "staging scope confirm."
            plan = nil
            assert_no_difference ["Message.count", "AiUsageReservation.count"] do
              post room_ai_generation_input_preview_path(@room), params: {preview: {
                mode: "beautify", contextual: true, draft_text: text, preset_id: "polish_clarity",
                instruction_revision: 1
              }}, as: :json
              assert_response :success
              plan = response.parsed_body
              assert_equal "ready", plan.fetch("context_status")
              assert_empty plan.fetch("source_ids")
              assert_equal instruction.content, plan.dig("room_instruction", "text")
              assert_equal 1, plan.dig("room_instruction", "revision_number")
              assert_equal "edit_own_draft_with_reference_context", plan.dig("effective_plan", "task")
              assert_equal "grok-4.3", plan.dig("effective_plan", "provider_request", "model")
              assert_equal true, plan.dig("effective_plan", "provider_request", "request_metadata", "room_instructions_included")
              assert_not_includes JSON.generate(plan.dig("effective_plan", "provider_request")), instruction.content
              assert_empty calls
              generate(plan, text)
              assert_response :unprocessable_entity
              assert_empty calls
            end
            assert_difference "AiUsageReservation.count", 1 do
              assert_no_difference "Message.count" do
                generate(plan, text, instruction_revision: 1)
                assert_response :success
              end
            end
            result = response.parsed_body
            wire, metadata = calls.sole
            assert_equal true, metadata.fetch(:room_instructions_included)
            assert_not_includes wire.fetch("input").first.fetch("content"), instruction.content
            assert_equal instruction.content, JSON.parse(wire.fetch("input").last.fetch("content")).dig("room_instruction", "text")
            assert_equal 1, result.dig("generation_details", "instruction_revision")
            assert_not_includes response.body, instruction.content
            assert_equal "settled", AiUsageReservation.sole.state
            proof = {token: result.fetch("provenance_token"), actor: @alice, room: @room, source_text: result.fetch("text")}
            assert AiWorkspace::DraftProvenance.valid?(**proof)
            @room.ai_instruction_revisions.create!(editor: @bob, revision_number: 2,
              content: "Purpose revised: review quantity only. Staging remains unapproved.")
            refute AiWorkspace::DraftProvenance.valid?(**proof)
            assert_no_difference "Message.count" do
              post room_messages_path(@room), params: {message: {
                body: "Never silently send fallback", send_variant: "ai", ai_body: result.fetch("text"),
                ai_source: result.fetch("text"), ai_proof: result.fetch("provenance_token")
              }}, headers: {"Accept" => "text/vnd.turbo-stream.html"}
              assert_response :unprocessable_entity
            end
          end
        end
      end
    end
  end

  test "instruction revision is opt in only and stale or malformed values fail closed" do
    @room.ai_instruction_revisions.create!(editor: @alice, revision_number: 1,
      content: "Preserve quantity investigation uncertainty.")
    with_fake_transport do |calls, path|
      plan = preview
      refute plan.key?("room_instruction")
      assert_no_difference ["Message.count", "AiUsageReservation.count"] do
        [nil, "1", 0, true, 2].each do |revision|
          post room_ai_generation_input_preview_path(@room), params: {preview: {
            mode: "beautify", contextual: true, draft_text: @draft, preset_id: "polish_clarity",
            instruction_revision: revision
          }}, as: :json
          assert_response :unprocessable_entity
        end
        post room_ai_generation_input_preview_path(@room), params: {preview: {
          mode: "beautify", draft_text: @draft, preset_id: "polish_clarity", instruction_revision: 1
        }}, as: :json
        assert_response :unprocessable_entity
      end
      assert_empty calls
      assert_not File.exist?(path)
    end
  end

end
