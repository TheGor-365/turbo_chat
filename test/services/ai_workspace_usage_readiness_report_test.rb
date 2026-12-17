# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "securerandom"

class AiWorkspaceUsageReadinessReportTest < ActiveSupport::TestCase
  test "absent empty and malformed legacy files are classified without creation or mutation" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "legacy.json")
      report = AiWorkspace::UsageReadinessReport.call(path: path)
      assert_equal "absent", report.dig(:legacy, :status)
      assert report.fetch(:legacy_gate_clear_at_inspection)
      assert_not File.exist?(path)
      {"{\"entries\":{}}" => "empty", "" => "unavailable_or_invalid",
        "{broken" => "unavailable_or_invalid", '{"entries":[]}' => "unavailable_or_invalid"}.each do |raw, status|
        File.binwrite(path, raw)
        report = AiWorkspace::UsageReadinessReport.call(path: path)
        assert_equal status, report.dig(:legacy, :status)
        assert_equal status == "empty", report.fetch(:legacy_gate_clear_at_inspection)
        assert_equal raw, File.binread(path)
      end
      assert_equal "unavailable_or_invalid", AiWorkspace::LegacyBudgetCutover.readiness(path: dir).fetch(:status)
      symlink = File.join(dir, "link")
      File.symlink(path, symlink)
      assert_equal "unavailable_or_invalid", AiWorkspace::LegacyBudgetCutover.readiness(path: symlink).fetch(:status)
      File.open(path, "rb") do |writer|
        assert writer.flock(File::LOCK_EX | File::LOCK_NB)
        assert_equal "unavailable_or_invalid", AiWorkspace::LegacyBudgetCutover.readiness(path: path).fetch(:status)
        assert_raises(AiWorkspace::Errors::BudgetExceeded) { AiWorkspace::LegacyBudgetCutover.assert_clear!(path: path) }
      end
    end
  end

  test "aggregate report preserves settled charges and unknown holds without exposing identities" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob], "private_#{[alice.id, bob.id].sort.join('_')}")
    Dir.mktmpdir do |dir|
      path = File.join(dir, "legacy.json")
      ledger = AiWorkspace::PostgresUsageLedger.new(legacy_path: path)
      settled, uncertain, reserved = %w[beautify contextual_answer translation].map do |purpose|
        ledger.reserve!(actor: alice, room: room, request_id: SecureRandom.uuid, purpose: purpose)
      end
      ledger.settle!(reservation: settled, cost_ticks: 7_268_500)
      ledger.mark_uncertain!(reservation: uncertain)
      raw = JSON.generate("entries" => {
        "a" * 64 => {"state" => "settled", "charged_ticks" => 500_000, "actor_id" => alice.id},
        "b" * 64 => {"state" => "reserved", "charged_ticks" => 1_000_000_000},
        "c" * 64 => {"state" => "private-unrecognized-marker", "charged_ticks" => -1}
      })
      File.binwrite(path, raw)
      before = AiUsageReservation.order(:id).map(&:attributes)
      assert_no_difference ["AiUsageReservation.count", "Message.count"] do
        report = AiWorkspace::UsageReadinessReport.call(path: path)
        assert_equal false, report.fetch(:legacy_gate_clear_at_inspection)
        assert_equal "nonempty_blocked", report.dig(:legacy, :status)
        assert_equal 3, report.dig(:legacy, :entry_count)
        assert_equal({"reserved" => 1, "settled" => 1, "invalid" => 1}, report.dig(:legacy, :state_counts))
        assert_equal 500_000, report.dig(:legacy, :valid_entry_ticks, "settled")
        assert_equal 1_000_000_000, report.dig(:legacy, :valid_entry_ticks, "reserved")
        assert_equal 2_000_000_000, report.dig(:postgres, :outstanding_allocated_ticks)
        assert_equal 7_268_500, report.dig(:postgres, :settled_actual_ticks)
        assert_equal 1, report.dig(:postgres, :states, "reserved", :count)
        assert_equal 1, report.dig(:postgres, :states, "uncertain", :count)
        assert_nil report.dig(:postgres, :states, "uncertain", :actual_ticks)
        assert_equal false, report.fetch(:paid_authorization)
        assert_equal false, report.fetch(:reconciliation_performed)
        serialized = JSON.generate(report)
        ["a" * 64, "b" * 64, "private-unrecognized-marker", settled.request_key_hash,
          reserved.request_key_hash, uncertain.request_key_hash, "actor_id", "room_id"].each do |private_value|
          assert_not_includes serialized, private_value
        end
        assert_raises(AiWorkspace::Errors::BudgetExceeded) { AiWorkspace::LegacyBudgetCutover.assert_clear!(path: path) }
      end
      assert_equal raw, File.binread(path)
      assert_equal before, AiUsageReservation.order(:id).map(&:attributes)
    end
  end
end
