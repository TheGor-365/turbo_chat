# frozen_string_literal: true

require "test_helper"
require "minitest/mock"

class AiWorkspaceConversationExtractiveSummaryV1Test < ActiveSupport::TestCase
  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @service = AiWorkspace::ConversationExtractiveSummaryV1.new
    @grant = AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob)
    @grant.grant!
    AiRoomContextConsent.find_or_initialize_by(room: @room, user: @alice).grant!
  end

  def read(**opts)
    @service.call(room: @room, actor: @alice, **opts)
  end

  test "versioned pages represent all eligible IDs over time with exact spans and explicit exclusions" do
    fact = "PostgreSQL migration is NOT approved."
    long = "Checkout investigation. " + ("Record evidence; " * 90) + fact +
      (" Record evidence;" * 90) + " Production is NOT authorized."
    first = @room.messages.create!(user: @bob, body: long)
    short = 17.times.map do |i|
      @room.messages.create!(user: @bob,
        body: "Checkout review #{i}: proposed scope only; no approved deadline.")
    end
    unsafe = @room.messages.create!(user: @bob, body: long + " unsafe@example.test")
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      initial = read(query: "PostgreSQL migration")
      assert_equal "local_extractive_review_not_ai", initial.fetch(:state)
      assert_equal 3, initial.fetch(:total_pages)
      assert_equal 19, initial.dig(:coverage, :total_messages)
      assert_equal 18, initial.dig(:coverage, :eligible_sources)
      assert_equal 1, initial.dig(:coverage, :excluded_messages)
      assert_equal 10, initial.dig(:coverage, :omitted_eligible_sources)
      assert_equal false, initial.dig(:coverage, :full_history_covered)
      token = initial.fetch(:review_token)
      all = [initial, read(page: 2, query: "PostgreSQL migration", token: token),
        read(page: 3, query: "PostgreSQL migration", token: token)]
      rows = all.flat_map { |result| result.fetch(:sources) }
      assert_equal [first.id, *short.map(&:id)], rows.map { |row| row.fetch(:id) }
      refute_includes rows.map { |row| row.fetch(:id) }, unsafe.id
      all.each do |result|
        assert_equal false, result.fetch(:provider_called)
        assert_equal false, result.fetch(:budget_reserved)
        assert_equal false, result.fetch(:message_sent)
        assert_operator result.dig(:coverage, :rendered_characters), :<=, 2_400
        assert_equal token, result.fetch(:review_token)
      end
      row = rows.first
      assert_includes row.fetch(:text), fact
      assert_includes row.fetch(:text), "Production is NOT authorized."
      assert_equal long.length, row.fetch(:source_characters)
      assert_equal row.fetch(:source_spans).map { |left,right| long[left...right] }
        .join(AiWorkspace::ContextTextPacking::GAP), row.fetch(:text)
      refute row.key?(:source_sha256)
      assert_equal initial, read(query: "PostgreSQL migration", token: token)
      assert_raises(AiWorkspace::Errors::InvalidSelection) { read(page: 2) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        read(page: 2, token: token, query: "payment integration")
      end
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        @service.call(room: @room, actor: @bob, page: 2,
          query: "PostgreSQL migration", token: token)
      end
    end
  end

  test "unselected source edit without timestamp invalidates all pages and old token" do
    sources = 9.times.map do |i|
      @room.messages.create!(user: @bob, body: "Scope checkpoint #{i}; approval pending.")
    end
    initial = read
    original_time = sources.last.updated_at
    sources.last.update_columns(body: "Scope changed without approval.")
    assert_equal original_time, sources.last.reload.updated_at
    assert_raises(AiWorkspace::Errors::InvalidSelection) { read(token: initial[:review_token]) }
    assert_raises(AiWorkspace::Errors::InvalidSelection) { read(page: 2, token: initial[:review_token]) }
    fresh = read
    assert_equal "Scope changed without approval.", read(page: 2, token: fresh[:review_token])
      .fetch(:sources).sole.fetch(:text)
    sources.last.destroy!
    assert_raises(AiWorkspace::Errors::InvalidSelection) { read(token: fresh[:review_token]) }
  end

  test "revoked author and former author excluded from fresh summaries and prior token rejected" do
    retained = @room.messages.create!(user: @alice, body: "Own approved context; no agreed price.")
    hidden = @room.messages.create!(user: @bob, body: "Private proposal; not confirmed.")
    initial = read
    @grant.revoke!
    assert_raises(AiWorkspace::Errors::InvalidSelection) { read(token: initial[:review_token]) }
    fresh = read
    assert_equal [retained.id], fresh.fetch(:sources).map { |row| row.fetch(:id) }
    refute_includes fresh.inspect, hidden.body
    @grant.grant!
    assert_raises(AiWorkspace::Errors::InvalidSelection) { read(token: initial[:review_token]) }
    @room.participants.where(user: @bob).delete_all
    assert_equal [retained.id], read.fetch(:sources).map { |row| row.fetch(:id) }
    assert_raises(AiWorkspace::Errors::Unauthorized) do
      @service.call(room: @room, actor: @bob)
    end
  end

  test "change between extraction and final snapshot prevents any returned page" do
    source = @room.messages.create!(user: @bob, body: "Check payment exclusion.")
    snapshot = AiWorkspace::ConversationCoverageSnapshotV2.new(
      access: AiWorkspace::RoomContextAccess::Independent.new)
    original = snapshot.method(:build)
    calls = 0
    wrapper = lambda do |room:, actor:|
      calls += 1
      source.update_columns(body: "Payment scope changed.") if calls == 2
      original.call(room: room, actor: actor)
    end
    snapshot.stub(:build, wrapper) do
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        AiWorkspace::ConversationExtractiveSummaryV1.new(snapshot: snapshot)
          .call(room: @room, actor: @alice)
      end
    end
    assert_equal 2, calls
  end
end
