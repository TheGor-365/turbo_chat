require "test_helper"
require "securerandom"
require "tmpdir"

class AiWorkspacePostgresUsageLedgerTest < ActiveSupport::TestCase
  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @now = Time.utc(2026, 11, 18, 13, 0)
    @ledger = AiWorkspace::PostgresUsageLedger.new(clock: -> { @now })
  end

  def reserve(actor: @alice, room: @room, id: SecureRandom.uuid, purpose: "beautify")
    @ledger.reserve!(actor: actor, room: room, request_id: id, purpose: purpose)
  end

  test "ordinary reservations retain no accounting row when outer scope rolls back" do
    assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count"] do
      ActiveRecord::Base.transaction(requires_new: true) do
        assert_equal "reserved", AiUsageReservation.find(reserve.id).state
        raise ActiveRecord::Rollback
      end
    end
    assert_equal "reserved", AiUsageReservation.find(reserve.id).state
  end

  test "database reservation and UUID uniqueness reject duplicate spending" do
    request_id = SecureRandom.uuid
    first = reserve(id: request_id)
    assert_equal "reserved", AiUsageReservation.find(first.id).state
    assert_equal AiWorkspace::PostgresUsageLedger::REQUEST_TICKS,
      AiUsageReservation.find(first.id).allocated_ticks
    assert_equal 64, first.request_key_hash.length
    assert_raises(AiWorkspace::Errors::BudgetExceeded) { reserve(id: request_id) }
    assert_equal 1, AiUsageReservation.count
    assert_equal 0, @room.messages.count
  end

  test "operation cooldown is shared across ledger instances and purposes" do
    fingerprint = "a" * 64
    first = @ledger.reserve!(actor: @alice, room: @room, request_id: SecureRandom.uuid,
      purpose: "beautify", operation_fingerprint: fingerprint)
    @ledger.settle!(reservation: first, cost_ticks: 500_000)
    alternate = AiWorkspace::PostgresUsageLedger.new(clock: -> { @now })
    assert_raises(AiWorkspace::Errors::BudgetExceeded) do
      alternate.reserve!(actor: @alice, room: @room, request_id: SecureRandom.uuid,
        purpose: "beautify", operation_fingerprint: fingerprint)
    end
    assert_equal 1, AiUsageReservation.count
    @now += 61
    second = alternate.reserve!(actor: @alice, room: @room, request_id: SecureRandom.uuid,
      purpose: "beautify", operation_fingerprint: fingerprint)
    assert_equal fingerprint, AiUsageReservation.find(second.id).operation_fingerprint
    assert_raises(AiWorkspace::Errors::BudgetExceeded) do
      alternate.reserve!(actor: @alice, room: @room, request_id: SecureRandom.uuid,
        purpose: "beautify", operation_fingerprint: "invalid")
    end
    assert_equal 2, AiUsageReservation.count
  end

  test "read-only capacity uses shared quotas and legacy cutover without exposing balances" do
    assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count"] do
      assert_nil @ledger.observe_capacity(actor: @alice, room: @room)
      assert_equal :usage_unavailable, @ledger.observe_capacity(actor: nil, room: @room)
    end
    holds = 3.times.map { reserve }
    assert_no_difference "AiUsageReservation.count" do
      assert_equal :shared_budget_unavailable, @ledger.observe_capacity(actor: @alice, room: @room)
      assert_raises(AiWorkspace::Errors::BudgetExceeded) { reserve }
    end
    @now += 86_400
    assert_equal :shared_budget_unavailable, @ledger.observe_capacity(actor: @alice, room: @room)
    @ledger.settle!(reservation: holds.first, cost_ticks: 0)
    assert_nil @ledger.observe_capacity(actor: @alice, room: @room)
    Dir.mktmpdir("capacity_cutover") do |dir|
      path = File.join(dir, "legacy.json")
      raw = '{"entries":{"old":{"state":"reserved"}}}'
      File.write(path, raw)
      blocked = AiWorkspace::PostgresUsageLedger.new(clock: -> { @now }, legacy_path: path)
      assert_no_difference "AiUsageReservation.count" do
        assert_equal :usage_unavailable, blocked.observe_capacity(actor: @alice, room: @room)
      end
      assert_equal raw, File.read(path)
    end
  end

  test "atomic daily cap rejects fourth reservation and limits persist across instances" do
    3.times { reserve }
    alternate = AiWorkspace::PostgresUsageLedger.new(clock: -> { @now })
    assert_raises(AiWorkspace::Errors::BudgetExceeded) do
      alternate.reserve!(actor: @alice, room: @room, request_id: SecureRandom.uuid,
        purpose: "contextual_answer")
    end
    assert_equal 3, AiUsageReservation.count
    assert_equal 0, @room.messages.count
  end

  test "settlement records actual cost, double settlement is idempotent, conflict denied" do
    row = reserve
    assert @ledger.settle!(reservation: row, cost_ticks: 200_000_000)
    assert @ledger.settle!(reservation: row, cost_ticks: 200_000_000)
    assert_equal "settled", AiUsageReservation.find(row.id).state
    assert_equal 200_000_000, AiUsageReservation.find(row.id).allocated_ticks
    assert_raises(AiWorkspace::Errors::BudgetExceeded) do
      @ledger.settle!(reservation: row, cost_ticks: 300_000_000)
    end
    assert_equal 1, AiUsageReservation.count
    2.times { reserve }
    assert_raises(AiWorkspace::Errors::BudgetExceeded) { reserve }
  end

  test "overage is written before denial and counted toward future budgets" do
    row = reserve
    assert_raises(AiWorkspace::Errors::BudgetExceeded) do
      @ledger.settle!(reservation: row, cost_ticks: 1_500_000_000)
    end
    persisted = AiUsageReservation.find(row.id)
    assert_equal "settled", persisted.state
    assert_equal 1_500_000_000, persisted.actual_ticks
    reserve
    assert_raises(AiWorkspace::Errors::BudgetExceeded) { reserve }
  end

  test "uncertain billing holds funds across times and blocks replay" do
    id = SecureRandom.uuid
    entry = reserve(id: id)
    assert @ledger.mark_uncertain!(reservation: entry)
    assert @ledger.mark_uncertain!(reservation: entry)
    assert_equal "uncertain", AiUsageReservation.find(entry.id).state
    assert_nil AiUsageReservation.find(entry.id).actual_ticks
    @now = Time.utc(2026, 12, 1)
    assert_raises(AiWorkspace::Errors::BudgetExceeded) { reserve(id: id) }
    assert @ledger.settle!(reservation: entry, cost_ticks: 400_000_000)
    assert_raises(AiWorkspace::Errors::BudgetExceeded) do
      @ledger.mark_uncertain!(reservation: entry)
    end
  end

  test "invalid IDs, foreign room or purpose and forged reservation are rejected" do
    outsider = User.create!(email: "usage-outsider@example.test",
      password: "test-password-123")
    assert_raises(AiWorkspace::Errors::BudgetExceeded) { reserve(actor: outsider) }
    assert_raises(AiWorkspace::Errors::BudgetExceeded) { reserve(id: "invalid") }
    assert_raises(AiWorkspace::Errors::BudgetExceeded) { reserve(purpose: "send_without_consent") }
    entry = reserve
    forged = entry.dup
    forged.request_key_hash = "0" * 64
    assert_raises(AiWorkspace::Errors::BudgetExceeded) do
      @ledger.settle!(reservation: forged, cost_ticks: 1)
    end
    assert_equal "reserved", AiUsageReservation.find(entry.id).state
  end

  test "global and room limits do not reset on each user" do
    # The budget is applied to every user in the same room even if each user
    # is individually below their own daily cap.
    3.times { reserve }
    3.times { reserve(actor: @bob) }
    assert_equal 6, AiUsageReservation.count
    assert_raises(AiWorkspace::Errors::BudgetExceeded) { reserve }
  end

  test "accounting creates no messages, deliverables, jobs or provider calls" do
    entry = reserve(purpose: "reply_unattended")
    assert_equal "reserved", AiUsageReservation.find(entry.id).state
    assert_equal 0, @room.messages.count
    assert_equal 0, AiDeliverable.count
    assert_equal false, AiWorkspace::Gateway.configured?
    assert_raises(AiWorkspace::Gateway::ProviderUnavailable) do
      AiWorkspace::Gateway.generate!
    end
  end
  test "cutover never ignores historical charges or unknown holds for any durable purpose" do
    Dir.mktmpdir("legacy_cutover") do |dir|
      path = File.join(dir, "legacy.json")
      ledger = AiWorkspace::PostgresUsageLedger.new(clock: -> { @now }, legacy_path: path)
      [ {"entries" => {"a" * 64 => {"state" => "settled", "charged_ticks" => 500_000}}},
        {"entries" => {"b" * 64 => {"state" => "reserved", "charged_ticks" => 1_000_000_000}}},
        {"entries" => {"c" * 64 => {"state" => "settled", "charged_ticks" => 0}}},
        {"entries" => []}, {"unexpected" => {}}
      ].each do |document|
        raw = JSON.generate(document)
        File.write(path, raw)
        assert_no_difference "AiUsageReservation.count" do
          %w[beautify contextual_answer reply_proposal conversation_outcome translation].each do |purpose|
            assert_raises(AiWorkspace::Errors::BudgetExceeded) do
              ledger.reserve!(actor: @alice, room: @room, request_id: SecureRandom.uuid, purpose: purpose)
            end
          end
        end
        assert_equal raw, File.read(path)
      end
      ["", "{broken"].each do |raw|
        File.write(path, raw)
        assert_raises(AiWorkspace::Errors::BudgetExceeded) do
          ledger.reserve!(actor: @alice, room: @room, request_id: SecureRandom.uuid, purpose: "reply_proposal")
        end
        assert_equal raw, File.read(path)
      end
      File.write(path, '{"entries":{}}')
      row = ledger.reserve!(actor: @alice, room: @room, request_id: SecureRandom.uuid, purpose: "reply_proposal")
      assert_equal "reserved", AiUsageReservation.find(row.id).state
      assert_equal '{"entries":{}}', File.read(path)
      File.write(path, '{"entries":{"old":{"state":"reserved"}}}')
      assert ledger.settle!(reservation: row, cost_ticks: 0)
      assert_equal "settled", AiUsageReservation.find(row.id).state
    end
  end

  test "cutover accepts absent file without creating it and denies nonregular path" do
    Dir.mktmpdir("legacy_cutover_absent") do |dir|
      path = File.join(dir, "legacy.json")
      ledger = AiWorkspace::PostgresUsageLedger.new(clock: -> { @now }, legacy_path: path)
      assert ledger.reserve!(actor: @alice, room: @room, request_id: SecureRandom.uuid,
        purpose: "conversation_outcome")
      assert_not File.exist?(path)
      Dir.mkdir(path)
      assert_raises(AiWorkspace::Errors::BudgetExceeded) do
        ledger.reserve!(actor: @alice, room: @room, request_id: SecureRandom.uuid,
          purpose: "reply_proposal")
      end
      assert_equal 1, AiUsageReservation.count
    end
  end
end
