require "test_helper"

class RoomAiContextPreviewsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @incoming = @room.messages.create!(user: @bob,
      body: "The Rails PostgreSQL client proposal requires review.")
  end

  def grant(user)
    AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
  end

  test "only explicit request returns bounded in-room sources and reasons without generation" do
    grant(@alice)
    grant(@bob)
    @room.messages.create!(user: @bob, body: "unsafe@example.test must not be returned")
    before = Message.count
    sign_in @alice
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      post preview_room_ai_context_path(@room),
        params: { preview: { hint: "Clarify the client proposal scope." } }
    end
    assert_response :success
    assert_equal "private, no-store", response.headers["Cache-Control"]
    payload = JSON.parse(response.body)
    assert payload.fetch("source_token").is_a?(String)
    assert_not payload.key?("prepared_review_token")
    assert_not payload.key?("prepared_request_id")
    assert_operator payload.fetch("source_token").length, :<, 4096
    assert_equal 7, payload.fetch("retrieval_version")
    assert_not payload.key?("request_envelope")
    # The latest consent-approved text and hint explicitly mention client proposal.
    assert_equal({ "version" => 1, "kind" => "client_proposal",
      "style_id" => "professional_client_reply" }, payload.fetch("smart_workflow"))
    assert_match(/recalculated/, payload.fetch("disclaimer"))
    plan = payload.fetch("business_plan")
    assert_equal "agency/client_proposal", plan.fetch("preset_key")
    assert_equal 1, plan.fetch("preset_version")
    assert_equal "client_proposal", plan.fetch("kind")
    assert_equal "suggestion_only", plan.fetch("execution_state")
    assert_equal true, plan.fetch("requires_human_review")
    assert_includes plan.fetch("required_sections"), "exclusions"
    assert_includes plan.fetch("review_checks"), "budget"
    assert_operator plan.fetch("source_count"), :>=, 1
    assert_not_includes plan.to_json, "Rails PostgreSQL"
    assert_not_includes plan.to_json, "unsafe@example.test"
    sources = payload.fetch("sources")
    assert sources.any?
    assert_operator sources.size, :<=, 9
    assert_operator sources.sum { |s| s.fetch("text").length }, :<=, 2_400
    entry = sources.find { |s| s.fetch("id") == @incoming.id }
    assert_equal "latest_incoming", entry.fetch("reason")
    assert_equal room_path(@room, focus: @incoming.id), entry.fetch("url")
    assert sources.all? { |s| %w[latest_incoming recent_turn keyword_match context_fallback].include?(s.fetch("reason")) }
    assert_not_includes response.body, "unsafe@example.test"
    assert_equal before, Message.count
  end

  test "blocked without eligible incoming history and on revoke" do
    grant(@alice)
    sign_in @alice
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      post preview_room_ai_context_path(@room), params: { preview: { hint: "" } }
      assert_response :unprocessable_entity
      grant(@bob)
      post preview_room_ai_context_path(@room), params: { preview: { hint: "" } }
      assert_response :success
      AiRoomContextConsent.find_by!(room: @room, user: @bob).revoke!
      post preview_room_ai_context_path(@room), params: { preview: { hint: "" } }
      assert_response :unprocessable_entity
    end
  end

  test "rejects outsider and departed member without returning content" do
    grant(@alice)
    grant(@bob)
    outsider = User.create!(email: "preview-outsider@example.test",
      password: "safe-password-123")
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      sign_in outsider
      post preview_room_ai_context_path(@room), params: { preview: { hint: "Rails" } }
      assert_response :forbidden
      sign_in @alice
      @room.participants.where(user: @alice).delete_all
      post preview_room_ai_context_path(@room), params: { preview: { hint: "Rails" } }
      assert_response :forbidden
    end
    assert_not_includes response.body, @incoming.body
  end

  test "rejects private data in author hint without echoing it" do
    grant(@alice)
    grant(@bob)
    sign_in @alice
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      post preview_room_ai_context_path(@room),
        params: { preview: { hint: "Send to unsafe@example.test" } }
    end
    assert_response :unprocessable_entity
    assert_not_includes response.body, "unsafe@example.test"
  end

  test "peer-only grant produces bounded preview and no withheld own source" do
    grant(@bob)
    own = @room.messages.create!(user: @alice, body: "Withheld private author note")
    sign_in @alice
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      post preview_room_ai_context_path(@room), params: { preview: { hint: "" } }
      assert_response :success
      payload = JSON.parse(response.body)
      assert_equal [@incoming.id], payload.fetch("sources").map { |row| row.fetch("id") }
      assert_not_includes response.body, own.body
      assert payload.fetch("source_token").present?
    end
  end

  test "explicit Reply review is free and binds the exact selected source and transport" do
    grant(@bob)
    detail = "The Rails PostgreSQL client proposal requires review. " +
      ("Verify the checkout parameters and test evidence before changing production. " * 7) +
      "No price or delivery date has been approved."
    @incoming.update!(body: detail)
    other = @room.messages.create!(user: @bob, body: "The earlier maintenance estimate is not approved.")
    own = @room.messages.create!(user: @alice, body: "Withheld internal note.")
    sign_in @alice
    hint = "Clarify scope without promising dates."
    access = AiWorkspace::RoomContextAccess::Independent.new
    full = AiWorkspace::ReplyContextBuilder.new(access: access).build(room: @room, actor: @alice, hint: hint)
    token = AiWorkspace::SourceSelection.issue(room: @room, actor: @alice,
      bundle: full, hint: hint, access: access)
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        post preview_room_ai_context_path(@room), params: { preview: { operation: "reply",
          hint: hint, source_token: token, source_ids: [@incoming.id] } }, as: :json
      end
      assert_response :success
      assert_equal "private, no-store", response.headers["Cache-Control"]
      payload = JSON.parse(response.body)
      assert_equal "reply", payload.fetch("operation")
      %w[provider_called budget_reserved message_sent automatic_send_active].each do |key|
        assert_equal false, payload.fetch(key)
      end
      assert_nil payload.fetch("kind")
      assert_equal "reply_proposal", payload.fetch("purpose")
      assert_equal AiWorkspace::PostgresUsageLedger::REQUEST_TICKS, payload.fetch("reserved_ticks")
      assert_equal [@incoming.id], payload.fetch("sources").map { |row| row.fetch("id") }
      assert_equal detail, payload.fetch("sources").first.fetch("text")
      assert_equal false, payload.fetch("sources").first.fetch("truncated")
      assert_equal room_path(@room, focus: @incoming.id), payload.fetch("sources").first.fetch("url")
      assert_not_includes response.body, own.body
      assert_not_includes response.body, other.body
      context = AiWorkspace::PreparedSpendReview.verify_legacy_context!(
        token: payload.fetch("prepared_review_token"), actor: @alice, room: @room,
        request_id: payload.fetch("prepared_request_id"),
        personal_revision: AiWorkspace::PersonalEnablement.read(actor: @alice).revision,
        hint: hint, source_token: token, selected_ids: [@incoming.id], access: access)
      assert_equal JSON.parse(context.transport.fetch(:body)), payload.fetch("provider_request")
      assert_equal false, payload.dig("provider_request", "store")
      assert_equal [], payload.dig("provider_request", "tools")
    end
  end

  test "explicit Task review binds task kind and is unavailable when task generation disabled" do
    grant(@bob)
    sign_in @alice
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        AiWorkspace::ContextTaskGeneration.stub(:enabled?, false) do
          post preview_room_ai_context_path(@room), params: { preview: {
            operation: "task", kind: "client_brief" } }, as: :json
          assert_response :service_unavailable
        end
        AiWorkspace::ContextTaskGeneration.stub(:enabled?, true) do
          post preview_room_ai_context_path(@room), params: { preview: {
            operation: "task", kind: "client_brief" } }, as: :json
          assert_response :success
          payload = JSON.parse(response.body)
          assert_equal "client_brief", payload.fetch("kind")
          assert_equal "conversation_outcome", payload.fetch("purpose")
          args = { actor: @alice, room: @room, request_id: payload.fetch("prepared_request_id"),
            personal_revision: AiWorkspace::PersonalEnablement.read(actor: @alice).revision,
            access: AiWorkspace::RoomContextAccess::Independent.new }
          context = AiWorkspace::PreparedSpendReview.verify_legacy_context!(
            token: payload.fetch("prepared_review_token"), kind: "client_brief", **args)
          assert_equal JSON.parse(context.transport.fetch(:body)), payload.fetch("provider_request")
          assert_raises(AiWorkspace::Errors::InvalidSelection) do
            AiWorkspace::PreparedSpendReview.verify_legacy_context!(
              token: payload.fetch("prepared_review_token"), kind: "action_items", **args)
          end
        end
      end
    end
  end

  test "prepared preview rejects malformed operation selection and non-owned request identity" do
    grant(@bob)
    sign_in @alice
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        [
          { operation: "answer" }, { operation: "task" },
          { operation: "reply", kind: nil },
          { operation: "reply", request_id: SecureRandom.uuid },
          { operation: "reply", source_ids: [@incoming.id] },
          { operation: "reply", source_token: "forged", source_ids: [@incoming.id.to_s] },
          { operation: "reply", hint: ["invalid"] },
          { operation: "reply", include_room_instructions: true }
        ].each do |preview|
          post preview_room_ai_context_path(@room), params: { preview: preview }, as: :json
          assert_response :unprocessable_entity
          assert_not_includes response.body, @incoming.body
        end
      end
    end
  end

  test "prepared review denies revoked source and personal OFF" do
    grant(@bob)
    sign_in @alice
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        AiRoomContextConsent.find_by!(room: @room, user: @bob).revoke!
        post preview_room_ai_context_path(@room), params: { preview: { operation: "reply" } }, as: :json
        assert_response :unprocessable_entity
        assert_not_includes response.body, @incoming.body
        grant(@bob)
        AiWorkspace::PersonalEnablement.write(actor: @alice, enabled: false,
          expected_revision: AiWorkspace::PersonalEnablement.read(actor: @alice).revision)
        post preview_room_ai_context_path(@room), params: { preview: { operation: "reply" } }, as: :json
        assert_response :unprocessable_entity
        assert_not_includes response.body, @incoming.body
      end
    end
  end
  test "more than nine complete sources survive discovery selection exact signed review and links without spending" do
    grant(@bob)
    extra = 11.times.map do |i|
      @room.messages.create!(user: @bob,
        body: "Client proposal scope checkpoint #{i}: price and deadline remain unconfirmed.")
    end
    ids = [@incoming.id, *extra.map(&:id)]
    sign_in @alice
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        post preview_room_ai_context_path(@room), params: {preview: {hint: ""}}, as: :json
        assert_response :success
        discovery = JSON.parse(response.body)
        assert_equal ids, discovery.fetch("sources").map { |row| row.fetch("id") }
        assert_not discovery.key?("prepared_review_token")
        post preview_room_ai_context_path(@room), params: {preview: {
          operation: "reply", hint: "", source_token: discovery.fetch("source_token"),
          source_ids: ids.reverse}}, as: :json
        assert_response :success
        prepared = JSON.parse(response.body)
        assert_equal ids, prepared.fetch("sources").map { |row| row.fetch("id") }
        assert_equal ids.map { |id| room_path(@room, focus: id) },
          prepared.fetch("sources").map { |row| row.fetch("url") }
        assert prepared.fetch("sources").none? { |row| row.fetch("truncated") }
        assert_equal false, prepared.fetch("provider_called")
        args = {actor: @alice, room: @room, request_id: prepared.fetch("prepared_request_id"),
          personal_revision: AiWorkspace::PersonalEnablement.read(actor: @alice).revision,
          hint: "", source_token: discovery.fetch("source_token"), selected_ids: ids.reverse,
          access: AiWorkspace::RoomContextAccess::Independent.new}
        review = AiWorkspace::PreparedSpendReview.verify_legacy_context!(
          token: prepared.fetch("prepared_review_token"), **args)
        assert_equal ids, review.bundle.source_ids
        assert_equal JSON.parse(review.transport.fetch(:body)), prepared.fetch("provider_request")
        AiRoomContextConsent.find_by!(room: @room, user: @bob).revoke!
        assert_raises(AiWorkspace::Errors::ConsentRequired, AiWorkspace::Errors::InvalidSelection) do
          AiWorkspace::PreparedSpendReview.verify_legacy_context!(
            token: prepared.fetch("prepared_review_token"), **args)
        end
      end
    end
  end
  test "free signed Reply preview includes exact gapped source ranges but never private source version" do
    grant(@bob)
    detail = ("Checkout proposal evidence is pending. " * 70) +
      "Production deployment is NOT approved; no deadline agreed."
    @incoming.update!(body: detail)
    sign_in @alice
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        post preview_room_ai_context_path(@room), params: {preview: {operation: "reply", hint: ""}}, as: :json
        assert_response :success
        payload = JSON.parse(response.body)
        row = payload.fetch("sources").sole
        assert_equal true, row.fetch("truncated")
        assert_equal detail.length, row.fetch("source_characters")
        spans = row.fetch("source_spans")
        assert_equal 2, spans.size
        assert_equal detail[spans.first[0]...spans.first[1]] + AiWorkspace::ContextTextPacking::GAP +
          detail[spans.last[0]...spans.last[1]], row.fetch("text")
        assert_includes row.fetch("text"), "Production deployment is NOT approved"
        transport = JSON.parse(payload.fetch("provider_request").fetch("input").last.fetch("content"))
        excerpt = transport.fetch("excerpts").sole
        assert_equal spans, excerpt.fetch("source_spans")
        assert_equal row.fetch("text"), excerpt.fetch("text")
        refute row.key?("source_version")
        refute excerpt.key?("source_version")
        assert_equal false, payload.fetch("provider_called")
        assert_equal false, payload.fetch("budget_reserved")
      end
    end
  end
  test "signed Reply transports the targeted internal source span exactly and rejects changed query" do
    grant(@bob)
    fact = "PostgreSQL migration is NOT approved."
    detail = ("Checkout evidence is pending. " * 65) + fact +
      (" Checkout evidence is pending." * 65) + " Production is NOT authorized."
    @incoming.update!(body: detail)
    hint = "PostgreSQL migration"
    sign_in @alice
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        post preview_room_ai_context_path(@room), params: {preview: {hint: hint}}, as: :json
        assert_response :success
        discovery = JSON.parse(response.body)
        post preview_room_ai_context_path(@room), params: {preview: {
          operation: "reply", hint: hint, source_token: discovery.fetch("source_token"),
          source_ids: [@incoming.id]}}, as: :json
        assert_response :success
        prepared = JSON.parse(response.body)
        row = prepared.fetch("sources").sole
        assert_equal 3, row.fetch("source_spans").size
        assert_includes row.fetch("text"), fact
        assert_equal row.fetch("source_spans").map { |first,last| detail[first...last] }
          .join(AiWorkspace::ContextTextPacking::GAP), row.fetch("text")
        excerpt = JSON.parse(prepared.fetch("provider_request").fetch("input").last.fetch("content"))
          .fetch("excerpts").sole
        assert_equal row.fetch("source_spans"), excerpt.fetch("source_spans")
        assert_equal row.fetch("text"), excerpt.fetch("text")
        assert_equal false, prepared.fetch("budget_reserved")
        post preview_room_ai_context_path(@room), params: {preview: {
          operation: "reply", hint: "Payment integration", source_token: discovery.fetch("source_token"),
          source_ids: [@incoming.id]}}, as: :json
        assert_response :unprocessable_entity
      end
    end
  end
end
