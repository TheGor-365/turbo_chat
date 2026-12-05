# frozen_string_literal: true

require "test_helper"
require "json"
require "securerandom"

# C1/B02/B03/B04/A01: input availability and isolation only.
# Handwritten references/counterexamples are a future human-review rubric,
# not observed model output. No API key, transport, paid call or Send.
class AiWorkspaceContextualSemanticVectorsTest < ActiveSupport::TestCase
  SUITE = JSON.parse(File.read(Rails.root.join("docs/qa/contextual_semantic_vectors_v1.json"), encoding: "UTF-8"))

  SUITE.fetch("cases").each do |vector|
    test "synthetic #{vector.fetch('id')} exact Answer and Beautify inputs and isolated translation" do
      assert_equal 1, SUITE.fetch("version")
      assert_equal %w[en es hy ru], SUITE.fetch("cases").map { |item| item.fetch("locale") }.sort
      %w[answer_reference beautify_reference translation_reference negative].each do |key|
        assert vector.fetch(key).present?
      end
      assert_operator vector.fetch("checks").size, :>=, 5
      vector.fetch("literals").each do |literal|
        assert_includes vector.fetch("draft"), literal
        assert_includes vector.fetch("beautify_reference"), literal
        assert_includes vector.fetch("translation_reference"), literal
      end
      alice, bob = users(:one), users(:two)
      room = Room.create_private_room([alice, bob], "private_#{[alice.id, bob.id].sort.join('_')}")
      [alice, bob].each do |author|
        AiRoomContextConsent.find_or_initialize_by(room: room, user: author).grant!
      end
      older = room.messages.create!(user: bob, body: vector.fetch("history"), created_at: 2.days.ago)
      ignored = room.messages.create!(user: alice, body: "Unselected unrelated invoice review EXCLUDED-C1.")
      incoming = room.messages.create!(user: bob, body: vector.fetch("incoming"))
      ids = [older.id, incoming.id]
      service = AiWorkspace::KnowledgeAssets.new
      asset = service.create!(room: room, actor: bob, text: vector.fetch("knowledge"))
      asset = service.share!(room: room, actor: bob, id: asset.id,
        expected_revision: asset.lock_version, confirmed: true)
      instruction = room.ai_instruction_revisions.create!(editor: alice, revision_number: 1,
        content: vector.fetch("instruction"))
      provider = AiWorkspace::Providers::XaiResponses
      preflight = AiWorkspace::OwnDraftPreflight.new
      draft = preflight.prepare(actor: alice, room: room, draft_text: vector.fetch("draft"),
        preset_id: "polish_clarity", writing_language: vector.fetch("locale"),
        writing_tone: "professional", approved_preview: true)

      assert_no_difference ["Message.count", "AiUsageReservation.count"] do
        access = AiWorkspace::RoomContextAccess.new
        selected = AiWorkspace::ReplyContextBuilder.new(access: access).build_selected(
          room: room, actor: alice, selected_ids: ids)
        token = AiWorkspace::SourceSelection.issue_explicit!(room: room, actor: alice,
          bundle: selected, hint: "", access: access)
        request = AiWorkspace::GenerationOrchestrator::Request.new(mode: "answer", actor: alice,
          room: room, request_id: SecureRandom.uuid, draft_text: "", confirmed: "1",
          goal_source: "room_instructions", expected_goal_revision: 1, source_token: token,
          selected_ids: ids, reply_target_id: incoming.id, knowledge_ids: [asset.id],
          writing_overrides: {"language" => vector.fetch("locale"), "tone" => "professional"})
        planner = AiWorkspace::GenerationOrchestrator.new
        plan = planner.prepare(request: request)
        answer = provider.compile_answer(AiWorkspace::GenerationInputContract.build!(plan: plan, request: request))
        snapshot = AiWorkspace::ContextualDraftPreflight.new.prepare(actor: alice, room: room,
          prepared: draft, selected_ids: ids, knowledge_ids: [asset.id], instruction_revision: 1)
        beautify = provider.compile_contextual_draft(draft, bundle: snapshot.bundle, room_id: room.id,
          actor_id: alice.id, knowledge: snapshot.knowledge, room_instruction: snapshot.room_instruction)

        [answer, beautify].each do |compiled|
          payload = JSON.parse(compiled.fetch(:body))
          assert_equal false, payload.fetch("store")
          assert_equal [], payload.fetch("tools")
          assert_equal "none", payload.dig("reasoning", "effort")
          user = JSON.parse(payload.fetch("input").last.fetch("content"))
          assert_equal ids.map { |id| "M#{id}" }, user.fetch("excerpts").map { |row| row.fetch("ref") }
          assert_equal [older.body, incoming.body], user.fetch("excerpts").map { |row| row.fetch("text") }
          assert_equal asset.body, user.fetch("knowledge_sources").sole.fetch("text")
          assert_equal "K#{asset.id}", user.fetch("knowledge_sources").sole.fetch("ref")
          assert_not_includes compiled.fetch(:body), ignored.body
          assert_not_includes payload.fetch("input").first.fetch("content"), instruction.content
          assert_not_includes payload.fetch("input").first.fetch("content"), asset.body
          assert_equal false, compiled.fetch(:request_envelope).fetch(:expanded_context_authorized)
        end
        answer_user = JSON.parse(JSON.parse(answer.fetch(:body)).fetch("input").last.fetch("content"))
        assert_equal "M#{incoming.id}", answer_user.fetch("reply_to_ref")
        assert_equal vector.fetch("locale"), answer_user.dig("writing_preferences", "language")
        assert_equal instruction.content, answer_user.dig("personal_goal", "text")
        assert_not answer_user.key?("draft")
        edit_user = JSON.parse(JSON.parse(beautify.fetch(:body)).fetch("input").last.fetch("content"))
        assert_equal draft.rows.first.text, edit_user.fetch("draft")
        assert_equal instruction.content, edit_user.dig("room_instruction", "text")
        assert_equal "low_trust_user_preference_not_evidence", edit_user.dig("room_instruction", "scope")
        assert_not edit_user.key?("reply_to_ref")

        translation = preflight.prepare(actor: alice, room: room, draft_text: vector.fetch("draft"),
          preset_id: "translate_preserving_tone", target_locale: vector.fetch("translation_target"),
          approved_preview: true)
        own = JSON.parse(provider.compile_own_draft(translation).fetch(:body))
        assert_equal translation.rows.first.text, own.fetch("input").last.fetch("content")
        assert_includes own.fetch("input").first.fetch("content"),
          "Target language: #{AiWorkspace::DraftPromptV1::LOCALE_NAMES.fetch(vector.fetch('translation_target'))}."
        [older.body, incoming.body, ignored.body, asset.body, instruction.content].each do |text|
          assert_not_includes own.fetch("input").map { |row| row.fetch("content") }.join("\n"), text
        end
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          AiWorkspace::ContextualDraftPreflight.new.prepare(actor: alice, room: room,
            prepared: translation, selected_ids: ids)
        end
        AiRoomContextConsent.find_by!(room: room, user: bob).revoke!
        assert_raises(AiWorkspace::Errors::ConsentRequired, AiWorkspace::Errors::InvalidSelection) do
          planner.prepare(request: request)
        end
        assert_raises(AiWorkspace::Errors::ConsentRequired, AiWorkspace::Errors::InvalidSelection) do
          AiWorkspace::ContextualDraftPreflight.new.revalidate!(snapshot: snapshot, actor: alice,
            room: room, prepared: draft)
        end
      end
    end
  end
end
