# frozen_string_literal: true

require "json"

module AiWorkspace
  # Read-only bridge for historical single-host budget data. Do not infer room
  # or purpose, reconstruct case-normalized UUIDs, or release unknown holds.
  class LegacyBudgetCutover
    MAX_BYTES = 8 * 1024 * 1024

    def self.assert_clear!(path:)
      entries = read_entries!(path: path)
      deny! unless entries.nil? || entries.empty?
      true
    end

    # Aggregate-only local diagnostics. This is NOT reconciliation or a
    # reservation permit. Unknown historical records stay blocked.
    def self.readiness(path:)
      entries = read_entries!(path: path)
      return {status: "absent", gate_clear: true, entry_count: 0}.freeze if entries.nil?
      return {status: "empty", gate_clear: true, entry_count: 0}.freeze if entries.empty?

      counts = {"reserved" => 0, "settled" => 0, "invalid" => 0}
      totals = {"reserved" => 0, "settled" => 0}
      entries.each do |key, row|
        valid = key.match?(/\A[0-9a-f]{64}\z/) && row.is_a?(Hash) &&
          totals.key?(row["state"]) && row["charged_ticks"].instance_of?(Integer) &&
          row["charged_ticks"] >= 0 &&
          (row["state"] != "reserved" || row["charged_ticks"] == LocalBudgetLedger::RESERVATION_TICKS)
        if valid
          counts[row["state"]] += 1
          totals[row["state"]] += row["charged_ticks"]
        else
          counts["invalid"] += 1
        end
      end
      {status: "nonempty_blocked", gate_clear: false, entry_count: entries.size,
        state_counts: counts.freeze, valid_entry_ticks: totals.freeze}.freeze
    rescue Errors::BudgetExceeded
      {status: "unavailable_or_invalid", gate_clear: false, entry_count: nil}.freeze
    end

    def self.read_entries!(path:)
      stat = begin
        File.lstat(path)
      rescue Errno::ENOENT
        return nil
      end
      deny! unless stat.file?
      File.open(path, File::RDONLY | File::NONBLOCK) do |file|
        deny! unless file.flock(File::LOCK_SH | File::LOCK_NB)
        current = file.stat
        deny! unless current.file? && current.dev == stat.dev && current.ino == stat.ino
        raw = file.read(MAX_BYTES + 1)
        deny! unless raw && raw.bytesize <= MAX_BYTES
        data = JSON.parse(raw)
        deny! unless data.is_a?(Hash) && data.keys == ["entries"] &&
          data["entries"].is_a?(Hash)
        data["entries"]
      end
    rescue IOError, SystemCallError, JSON::ParserError, ArgumentError, TypeError
      deny!
    end
    private_class_method :read_entries!

    def self.deny!
      raise Errors::BudgetExceeded, "Historical development budget requires reconciliation."
    end
    private_class_method :deny!
  end
end
