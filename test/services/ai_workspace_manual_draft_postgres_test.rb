require "test_helper"
require "minitest/mock"
require_relative "../support/prepared_draft_review_fixture"

class AiWorkspaceManualDraftPostgresTest < ActiveSupport::TestCase
  include PreparedDraftReviewFixture
  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @args = {actor: @alice, room: @room, draft_text: "Review the orders quantity.",
      preset_id: "polish_clarity", confirmed: "1"}
  end

  def with_service(&block)
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      ENV.stub(:fetch, "xai-test-only-no-network", &block)
    end
  end

  test "default ledger settles measured cost and rejects duplicate operation without sending" do
    calls = 0
    fake = Object.new
    fake.define_singleton_method(:generate!) do |prepared|
      calls += 1
      AiWorkspace::Providers::XaiResponses::Result.new(
        text: "Please review the order quantity.", model: "grok-4.3", cost_in_usd_ticks: 500_000)
    end
    service = AiWorkspace::ManualDraftGeneration.new(provider_factory: ->(_key) { fake })
    with_service do
      assert_no_difference "Message.count" do
        reviewed = signed_draft_args(@args.merge(request_id: SecureRandom.uuid))
        result = service.call(**reviewed)
        assert_equal 500_000, result.cost_ticks
        assert_raises(AiWorkspace::Errors::BudgetExceeded) do
          service.call(**reviewed)
        end
        assert_raises(AiWorkspace::Errors::BudgetExceeded) do
          service.call(**signed_draft_args(@args.merge(request_id: SecureRandom.uuid)))
        end
      end
    end
    assert_equal 1, calls
    row = AiUsageReservation.where(user: @alice, room: @room).sole
    assert_equal "beautify", row.purpose
    assert_equal "settled", row.state
    assert_equal 500_000, row.actual_ticks
    assert_equal 500_000, row.allocated_ticks
    assert_match AiUsageReservation::SHA, row.operation_fingerprint
  end

  test "unknown provider outcome retains reserve and blocks duplicate operation" do
    calls = 0
    fake = Object.new
    fake.define_singleton_method(:generate!) do |prepared|
      calls += 1
      raise AiWorkspace::Providers::XaiResponses::ProviderUnavailable, "synthetic timeout"
    end
    service = AiWorkspace::ManualDraftGeneration.new(provider_factory: ->(_key) { fake })
    with_service do
      assert_no_difference "Message.count" do
        assert_raises(AiWorkspace::Errors::ProviderUnavailable) do
          service.call(**signed_draft_args(@args.merge(request_id: SecureRandom.uuid)))
        end
        assert_raises(AiWorkspace::Errors::BudgetExceeded) do
          service.call(**signed_draft_args(@args.merge(request_id: SecureRandom.uuid)))
        end
      end
    end
    assert_equal 1, calls
    row = AiUsageReservation.where(user: @alice, room: @room).sole
    assert_equal "uncertain", row.state
    assert_nil row.actual_ticks
    assert_equal AiWorkspace::PostgresUsageLedger::REQUEST_TICKS, row.allocated_ticks
  end

  test "missing malformed and forged draft reviews cannot reach reservation or provider" do
    ledger = AiWorkspace::PostgresUsageLedger.new
    ledger.define_singleton_method(:reserve!) { |**_| raise "Unexpected reservation" }
    service = AiWorkspace::ManualDraftGeneration.new(ledger: ledger,
      provider_factory: ->(_key) { flunk "No provider dispatch expected" })
    with_service do
      assert_no_difference ["AiUsageReservation.count", "Message.count"] do
        [nil, "", "forged", "x" * 4097, {unexpected: "token"}].each do |token|
          assert_raises(AiWorkspace::Errors::InvalidSelection) do
            service.call(**@args, request_id: SecureRandom.uuid, prepared_review_token: token)
          end
        end
      end
    end
  end

  test "review expiring after reservation settles zero without provider dispatch" do
    ledger = AiWorkspace::PostgresUsageLedger.new
    original_reserve = ledger.method(:reserve!)
    clock = self
    ledger.define_singleton_method(:reserve!) do |**args|
      result = original_reserve.call(**args)
      clock.travel 11.minutes
      result
    end
    service = AiWorkspace::ManualDraftGeneration.new(ledger: ledger,
      provider_factory: ->(_key) { flunk "No provider dispatch expected" })
    with_service do
      assert_no_difference "Message.count" do
        reviewed = signed_draft_args(@args.merge(request_id: SecureRandom.uuid))
        assert_raises(AiWorkspace::Errors::InvalidSelection) { service.call(**reviewed) }
      end
    end
    row = AiUsageReservation.where(user: @alice, room: @room).sole
    assert_equal "settled", row.state
    assert_equal 0, row.actual_ticks
    assert_equal 0, row.allocated_ticks
  ensure
    travel_back
  end

  test "personal revocation after reservation settles zero before provider dispatch" do
    ledger = AiWorkspace::PostgresUsageLedger.new
    original_reserve = ledger.method(:reserve!)
    actor = @alice
    ledger.define_singleton_method(:reserve!) do |**args|
      result = original_reserve.call(**args)
      revision = AiWorkspace::PersonalEnablement.read(actor: actor).revision
      AiWorkspace::PersonalEnablement.write(actor: actor, enabled: false, expected_revision: revision)
      result
    end
    service = AiWorkspace::ManualDraftGeneration.new(ledger: ledger,
      provider_factory: ->(_key) { flunk "No provider dispatch expected" })
    with_service do
      assert_no_difference "Message.count" do
        assert_raises(AiWorkspace::Errors::ConsentRequired) do
          service.call(**signed_draft_args(@args.merge(request_id: SecureRandom.uuid)))
        end
      end
    end
    row = AiUsageReservation.where(user: @alice, room: @room).sole
    assert_equal "settled", row.state
    assert_equal 0, row.actual_ticks
    assert_equal 0, row.allocated_ticks
  end
end
