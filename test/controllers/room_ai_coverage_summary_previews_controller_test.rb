# frozen_string_literal: true

require "test_helper"
require "minitest/mock"
require "securerandom"

class RoomAiCoverageSummaryPreviewsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @path = room_ai_coverage_summary_preview_path(@room)
    @grant = AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob)
    @grant.grant!
    AiRoomContextConsent.find_or_initialize_by(room: @room, user: @alice).grant!
  end

  def review(**attributes)
    post @path, params: { preview: attributes }, as: :json
  end

  test "private POST returns versioned extractive pages and original links with no provider or reservation" do
    fact = "PostgreSQL migration is NOT approved."
    text = "Checkout investigation. " + ("Record evidence; " * 90) + fact +
      (" Record evidence;" * 90) + " Production is NOT authorized."
    source = @room.messages.create!(user: @bob, body: text)
    rest = 8.times.map do |i|
      @room.messages.create!(user: @bob, body: "Checkout checkpoint #{i}: no agreed deadline.")
    end
    hidden = @room.messages.create!(user: @bob, body: "Do not disclose unsafe@example.test")
    sign_in @alice
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      review(query: "PostgreSQL migration")
      assert_response :success
      assert_equal "private, no-store", response.headers["Cache-Control"]
      assert_equal "nosniff", response.headers["X-Content-Type-Options"]
      first = response.parsed_body
      assert_equal "local_extractive_review_not_ai", first.fetch("state")
      assert_equal 9, first.dig("coverage", "eligible_sources")
      assert_equal 1, first.dig("coverage", "excluded_messages")
      assert_equal 1, first.dig("coverage", "omitted_eligible_sources")
      assert_equal false, first.dig("coverage", "full_history_covered")
      assert_equal [source.id, *rest.first(7).map(&:id)], first.fetch("sources").map { |row| row.fetch("id") }
      row = first.fetch("sources").first
      assert_includes row.fetch("text"), fact
      assert_equal row.fetch("source_spans").map { |left,right| text[left...right] }
        .join(AiWorkspace::ContextTextPacking::GAP), row.fetch("text")
      assert_equal room_path(@room, focus: source.id), row.fetch("url")
      assert_not_includes response.body, hidden.body
      assert_equal false, first.fetch("provider_called")
      assert_equal false, first.fetch("budget_reserved")
      assert_equal false, first.fetch("message_sent")
      token = first.fetch("review_token")
      assert_operator token.bytesize, :<=, 4096
      review(page: 2, query: "PostgreSQL migration", token: token)
      assert_response :success
      second = response.parsed_body
      assert_equal [rest.last.id], second.fetch("sources").map { |item| item.fetch("id") }
      assert_equal room_path(@room, focus: rest.last.id), second.fetch("sources").sole.fetch("url")
      assert_equal false, second.fetch("has_more")
      assert_equal token, second.fetch("review_token")
    end
  end

  test "unknown fields invalid shapes changed queries and missing receipt fail closed without echo" do
    source = @room.messages.create!(user: @bob, body: "Checkout private scope remains unconfirmed.")
    8.times { |i| @room.messages.create!(user: @bob, body: "Review checkpoint #{i}.") }
    sign_in @alice
    review(query: "Checkout")
    assert_response :success
    token = response.parsed_body.fetch("review_token")
    [{page: 2}, {page: "2"}, {query: ["Checkout"]}, {token: nil},
     {page: 2, query: "Payment", token: token}, {source_ids: [source.id]}].each do |attrs|
      review(**attrs)
      assert_response :unprocessable_entity
      assert_not_includes response.body, source.body
      assert_not_includes response.body, token
    end
  end

  test "summary receipt cannot authorize signed generation source selection or survive revocation" do
    source = @room.messages.create!(user: @bob, body: "Checkout validation proposal; no deadline agreed.")
    sign_in @alice
    review(query: "Checkout")
    assert_response :success
    token = response.parsed_body.fetch("review_token")
    access = AiWorkspace::RoomContextAccess::Independent.new
    bundle = AiWorkspace::ReplyContextBuilder.new(access: access).build(
      room: @room, actor: @alice, hint: "Checkout")
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      AiWorkspace::SourceSelection.apply!(room: @room, actor: @alice,
        bundle: bundle, hint: "Checkout", source_token: token,
        selected_ids: [source.id], access: access)
    end
    @grant.revoke!
    review(query: "Checkout", token: token)
    assert_response :unprocessable_entity
    review(query: "Checkout")
    assert_response :success
    assert_empty response.parsed_body.fetch("sources")
    assert_not_includes response.body, source.body
  end

  test "unauthenticated outsider and public room cannot inspect summaries" do
    source = @room.messages.create!(user: @bob, body: "Confidential checkout scope.")
    review
    assert_response :unauthorized
    outsider = User.create!(email: "summary-outsider@example.test", password: "secure-password-123")
    sign_in outsider
    review
    assert_response :forbidden
    assert_not_includes response.body, source.body
    sign_out outsider
    public_room = Room.create!(name: "Public summary unavailable")
    public_room.joinables.create!(user: @alice)
    sign_in @alice
    post room_ai_coverage_summary_preview_path(public_room), params: {preview: {}}, as: :json
    assert_response :forbidden
    post room_ai_coverage_summary_preview_path(@room.id + 1_000_000), params: {preview: {}}, as: :json
    assert_response :not_found
  end

  test "summary throttle returns retry metadata before reading any history" do
    sign_in @alice
    AiWorkspace::ConversationExtractiveSummaryV1.stub(:new, ->(**) { flunk "throttled request read history" }) do
      RequestThrottle.stub(:exceeded?, ->(**options) {
        assert_equal "ai-coverage-summary-preview", options.fetch(:scope)
        assert_equal 8, options.fetch(:limit)
        true
      }) do
        review
        assert_response :too_many_requests
        assert_equal "60", response.headers["Retry-After"]
        assert_equal "no-store", response.headers["Cache-Control"]
      end
    end
  end
end
