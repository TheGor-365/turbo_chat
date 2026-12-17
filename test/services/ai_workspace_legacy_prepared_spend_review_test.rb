require "test_helper"

class AiWorkspaceLegacyPreparedSpendReviewTest < ActiveSupport::TestCase
  include ActiveSupport::Testing::TimeHelpers

  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @grant = AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob)
    @grant.grant!
    @source = @room.messages.create!(user: @bob,
      body: "Please estimate the inventory reconciliation. Friday is not approved.")
    @args = { actor: @alice, room: @room, request_id: SecureRandom.uuid,
      personal_revision: AiWorkspace::PersonalEnablement.read(actor: @alice).revision,
      access: AiWorkspace::RoomContextAccess::Independent.new }
    @review = AiWorkspace::PreparedSpendReview
  end

  test "read-only signed Reply and all task kinds bind the actual compiler and scope" do
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      [nil, "conversation_summary", "action_items", "client_brief",
        "client_proposal", "content_outline"].each do |kind|
        args = @args.merge(kind: kind, hint: "Do not promise a delivery date.")
        prepared = @review.issue_legacy_context!(**args)
        context = prepared.context
        expected = if kind.nil?
          AiWorkspace::Providers::XaiResponses.compile_reply(context.bundle, hint: context.hint)
        else
          AiWorkspace::Providers::XaiResponses.compile_context_task(context.bundle, kind: kind, hint: context.hint)
        end
        assert_equal expected, context.transport
        assert_equal [@source.id], context.bundle.source_ids
        assert_equal @args.fetch(:request_id), prepared.request_id
        assert_equal context, @review.verify_legacy_context!(token: prepared.token, **args)
        payload = Rails.application.message_verifier("ai-workspace/prepared-spend-review/v1").verified(prepared.token)
        assert_equal(kind.nil? ? "reply_proposal" : "conversation_outcome", payload.fetch("purpose"))
        assert_equal AiWorkspace::PostgresUsageLedger::REQUEST_TICKS, payload.fetch("reserved_ticks")
        refute_includes payload.to_json, @source.body
        refute_includes payload.to_json, context.hint
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          @review.verify_legacy_context!(token: prepared.token, **args.merge(kind: kind.nil? ? "client_brief" : nil))
        end
      end
    end
  end

  test "signed selected sources cannot expand and source version drift invalidates even identical text" do
    @room.messages.create!(user: @bob, body: "The catalogue count is still under review.")
    full = AiWorkspace::ReplyContextBuilder.new(access: @args.fetch(:access)).build(room: @room, actor: @alice)
    source_token = AiWorkspace::SourceSelection.issue(room: @room, actor: @alice,
      bundle: full, hint: "", access: @args.fetch(:access))
    args = @args.merge(source_token: source_token, selected_ids: [@source.id])
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      prepared = @review.issue_legacy_context!(**args)
      assert_equal [@source.id], prepared.context.bundle.source_ids
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        @review.verify_legacy_context!(token: prepared.token, **args.merge(selected_ids: full.source_ids))
      end
      @source.update_column(:updated_at, @source.updated_at + 2.seconds)
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        @review.verify_legacy_context!(token: prepared.token, **args)
      end
    end
  end

  test "missing tampered expired wrong request and revoked permission fail without spending" do
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      prepared = @review.issue_legacy_context!(**@args)
      [nil, "", "forged", prepared.token + "x", "x" * 4097].each do |token|
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          @review.verify_legacy_context!(token: token, **@args)
        end
      end
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        @review.verify_legacy_context!(token: prepared.token, **@args.merge(request_id: SecureRandom.uuid))
      end
      travel 11.minutes do
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          @review.verify_legacy_context!(token: prepared.token, **@args)
        end
      end
      @grant.revoke!
      assert_raises(AiWorkspace::Errors::InvalidSelection, AiWorkspace::Errors::ConsentRequired) do
        @review.verify_legacy_context!(token: prepared.token, **@args)
      end
    end
  end

  test "legacy unanimous policy remains default and personal OFF blocks review" do
    assert_raises(AiWorkspace::Errors::ConsentRequired) do
      @review.issue_legacy_context!(**@args.except(:access))
    end
    prepared = @review.issue_legacy_context!(**@args)
    AiWorkspace::PersonalEnablement.write(actor: @alice, enabled: false,
      expected_revision: @args.fetch(:personal_revision))
    assert_raises(AiWorkspace::Errors::ConsentRequired) do
      @review.verify_legacy_context!(token: prepared.token, **@args)
    end
  end
end
