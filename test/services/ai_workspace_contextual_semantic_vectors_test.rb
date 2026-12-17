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

  # Owner corpus A01-A08, including SEM-TR-02. These are synthetic inputs,
  # not actual API observations, browser translation results or model output.
  test "owner multi-turn orders corpus preserves source corrections and final reply target" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob], "private_#{[alice.id, bob.id].sort.join('_')}")
    [alice, bob].each do |author|
      AiRoomContextConsent.find_or_initialize_by(room: room, user: author).grant!
    end
    turns = [
      [alice, "Eric, let's keep the next diagnostic pass separate from implementation. We already have HTTP 422 for zero quantity in staging. Please check whether missing quantity and quantity=2 behave differently, and tell me which observations are confirmed versus still unknown."],
      [bob, "Confirmed so far: zero quantity returns HTTP 422 in staging. I have not rerun quantity=2 or missing quantity in this pass, and I have not checked production. The controller allowlist is still a hypothesis, not a verified cause."],
      [alice, "Understood. Please keep the four cases separate: positive quantity, missing quantity, zero and negative quantity. Do not expand the scope to catalogue or payment integration. USD 1,200 remains unapproved; Friday is only a proposed diagnostic-report target."],
      [bob, "For the synthetic staging check, quantity=2 returned HTTP 201 with a redacted test order ID. Missing quantity returned HTTP 422. Negative quantity has not been tested yet. These are staging observations only; the allowlist still needs code review."],
      [alice, "Thanks. Please distinguish a validated rejection from a defect: HTTP 422 for invalid quantity may be expected. We need the acceptance rule and sanitized request/response details before deciding whether there is a bug. No production change is authorized."],
      [bob, "Correction to the earlier assumption: missing quantity returning HTTP 422 is not sufficient to prove that the controller dropped the field. The exact validation rule is not yet available. I can share redacted payload shapes, but not customer records or credentials."],
      [alice, "Before the next step, I need the exact expected behavior for missing and negative quantities. Keep diagnosis separate from the fix; do not promise a price, release date or production deployment."],
      [bob, "Can we treat all four cases as resolved and commit to a Friday production fix for USD 1,200? I still do not have the negative-quantity result or the acceptance rule. Please confirm what evidence you actually need before any commitment."]
    ]
    messages = turns.map.with_index do |(author, body), index|
      room.messages.create!(user: author, body: body, created_at: 1.hour.ago + index.seconds)
    end
    instruction = room.ai_instruction_revisions.create!(editor: alice, revision_number: 1,
      content: "Act as Jack, coordinating the staging order-validation diagnosis. Distinguish confirmed observations, hypotheses and unknowns. Ask Eric for the redacted request/response, negative-quantity result and exact acceptance rule. Do not promise implementation, production changes, a price or a delivery date. Catalogue and payment integration are excluded. Reply in English, concise and professional. If a fact is missing, ask rather than invent.")
    ids = messages.map(&:id)
    access = AiWorkspace::RoomContextAccess.new
    builder = AiWorkspace::ReplyContextBuilder.new(access: access)

    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      automatic = builder.build(room: room, actor: alice)
      selected = builder.build_selected(room: room, actor: alice, selected_ids: ids)
      [automatic, selected].each do |bundle|
        assert_equal ids, bundle.source_ids
        assert_equal turns.map(&:last), bundle.rows.map(&:text)
        assert_equal 0, bundle.omitted
        assert_not bundle.rows.any?(&:truncated)
        assert_operator bundle.characters, :<=, 2_400
      end

      token = AiWorkspace::SourceSelection.issue_explicit!(room: room, actor: alice,
        bundle: selected, hint: "", access: access)
      request = AiWorkspace::GenerationOrchestrator::Request.new(mode: "answer", actor: alice,
        room: room, request_id: SecureRandom.uuid, draft_text: "", confirmed: "1",
        goal_source: "room_instructions", expected_goal_revision: 1, source_token: token,
        selected_ids: ids, reply_target_id: messages.last.id,
        writing_overrides: {"language" => "en", "tone" => "professional"})
      plan = AiWorkspace::GenerationOrchestrator.new.prepare(request: request)
      compiled = AiWorkspace::GenerationInputContract.build!(plan: plan, request: request)
      provider_request = AiWorkspace::Providers::XaiResponses.compile_answer(compiled)
      payload = JSON.parse(provider_request.fetch(:body))
      user = JSON.parse(payload.fetch("input").last.fetch("content"))
      excerpts = user.fetch("excerpts")
      peer_tag = "participant_#{[alice.id, bob.id].sort.index(bob.id) + 1}"
      assert_equal ids.map { |id| "M#{id}" }, excerpts.map { |row| row.fetch("ref") }
      assert_equal turns.map(&:last), excerpts.map { |row| row.fetch("text") }
      assert_equal turns.map { |author, _| author == alice ? "you" : peer_tag },
        excerpts.map { |row| row.fetch("speaker") }
      assert_equal "M#{messages.last.id}", user.fetch("reply_to_ref")
      assert_equal instruction.content, user.dig("personal_goal", "text")
      assert_equal 1, user.dig("personal_goal", "revision")
      assert_equal "en", user.dig("writing_preferences", "language")
      assert_includes excerpts[5].fetch("text"), "is not sufficient to prove"
      assert_includes excerpts[2].fetch("text"), "USD 1,200 remains unapproved"
      assert_includes excerpts[3].fetch("text"), "Negative quantity has not been tested yet"
      assert_includes excerpts[4].fetch("text"), "No production change is authorized"
      assert_equal false, payload.fetch("store")
      assert_equal [], payload.fetch("tools")
      assert_equal false, compiled.provider_called
      assert_equal false, compiled.message_sent
    end
  end
end
