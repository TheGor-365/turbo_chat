# frozen_string_literal: true

# Deliberately not a boot hook, daemon, job adapter or production command.
# Use only a separately provisioned, disposable preview database.
# No implicit development database fallback; no provider or Send.
abort "Product preview runner requires an explicit isolated preview database" unless
  %w[test development].include?(ENV["RAILS_ENV"]) &&
  ENV["DIALOGUE_PRODUCT_PREVIEW_DB"] == "turbo_chat_product_preview" &&
  ENV["DIALOGUE_PRODUCT_PREVIEW_CONFIRM"] == "1" &&
  ARGV.empty?

require "json"
require_relative "../config/environment"

report = AiWorkspace::DialogueProductRunner.new.run!(
  expected_database: ENV.fetch("DIALOGUE_PRODUCT_PREVIEW_DB"), confirmed: true)
# Aggregate status only. Cursor is a service-level continuation contract,
# not a persisted checkpoint. This smoke entry must not claim all scopes
# were visited when the finite page budget was reached.
puts JSON.generate(status: report.status, pages: report.pages, counts: report.counts,
  more_work: !report.next_cursor.nil?, paid_authorized: false, send_authorized: false)
exit(report.status == :sweep_complete ? 0 : 2)
