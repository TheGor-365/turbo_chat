# frozen_string_literal: true

require "json"

module AiWorkspace
  # Read-only bridge for historical single-host budget data. Do not infer room
  # or purpose, reconstruct case-normalized UUIDs, or release unknown holds.
  class LegacyBudgetCutover
    MAX_BYTES = 8 * 1024 * 1024

    def self.assert_clear!(path:)
      stat = begin
        File.lstat(path)
      rescue Errno::ENOENT
        return true
      end
      deny! unless stat.file?
      File.open(path, "rb") do |file|
        deny! unless file.flock(File::LOCK_SH)
        current = file.stat
        deny! unless current.file? && current.dev == stat.dev && current.ino == stat.ino
        raw = file.read(MAX_BYTES + 1)
        deny! unless raw && raw.bytesize <= MAX_BYTES
        data = JSON.parse(raw)
        deny! unless data.is_a?(Hash) && data.keys == ["entries"] &&
          data["entries"].is_a?(Hash) && data["entries"].empty?
      end
      true
    rescue IOError, SystemCallError, JSON::ParserError, ArgumentError, TypeError
      deny!
    end

    def self.deny!
      raise Errors::BudgetExceeded, "Historical development budget requires reconciliation."
    end
    private_class_method :deny!
  end
end
