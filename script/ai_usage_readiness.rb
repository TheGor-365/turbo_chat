# frozen_string_literal: true

# Run only inside the intended local development web container:
# docker compose exec -T web bin/rails runner script/ai_usage_readiness.rb
# No file creation, migration, provider call or ledger mutation.
require "json"

unless Rails.env.development?
  abort "AI_USAGE_READINESS: development only"
end

begin
  report = AiWorkspace::UsageReadinessReport.call
  puts JSON.generate(report)
  exit(report.fetch(:legacy_gate_clear_at_inspection) &&
    report.fetch(:postgres).fetch(:unknown_state_count).zero? ? 0 : 2)
rescue StandardError
  # Do not emit database connection details, paths, or exception payloads.
  warn "AI_USAGE_READINESS: unavailable"
  exit 2
end
