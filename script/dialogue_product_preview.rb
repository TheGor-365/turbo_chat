# frozen_string_literal: true

# Deliberately not a boot hook, daemon, job adapter or production command.
# Use only a separately provisioned, disposable preview database.
# No implicit development database fallback; no provider or Send.
abort "Product preview runner requires an explicit isolated preview database" unless
  %w[test development].include?(ENV["RAILS_ENV"]) &&
  ENV["DIALOGUE_PRODUCT_PREVIEW_DB"] == "turbo_chat_product_preview" &&
  ENV["DIALOGUE_PRODUCT_PREVIEW_CONFIRM"] == "1" &&
  ENV["DIALOGUE_PRODUCT_PREVIEW_STATE_DIR"] && !ENV["DIALOGUE_PRODUCT_PREVIEW_STATE_DIR"].empty? &&
  (ARGV.empty? || ARGV == ["--supervised"])

require "json"
supervised = ARGV == ["--supervised"]
if supervised
  require_relative "lib/dialogue_product_supervisor"
  begin
    DialogueProductPreviewSupervisor::Configuration.new(ENV, [])
  rescue DialogueProductPreviewSupervisor::InvalidConfiguration
    exit 4
  end
  ARGV.clear
end
require_relative "../config/environment"

begin
  if supervised
    AiWorkspace::DialogueProductRunner.new.preflight!(
      expected_database: ENV.fetch("DIALOGUE_PRODUCT_PREVIEW_DB"), confirmed: true)
    DialogueProductPreviewSupervisor::Configuration.validate_mount!(
      ENV.fetch("DIALOGUE_PRODUCT_PREVIEW_STATE_DIR"))
  end
  report = AiWorkspace::DialogueProductCheckpoint.new.run!(
    directory: ENV.fetch("DIALOGUE_PRODUCT_PREVIEW_STATE_DIR"),
    expected_database: ENV.fetch("DIALOGUE_PRODUCT_PREVIEW_DB"), confirmed: true)
rescue AiWorkspace::DialogueProductCheckpoint::Busy
  puts JSON.generate(status: "busy", paid_authorized: false, send_authorized: false)
  exit 3
rescue AiWorkspace::Errors::InvalidSelection, AiWorkspace::Errors::Unauthorized, SystemCallError => error
  raise error unless supervised
  exit 4
rescue StandardError => error
  if supervised && error.is_a?(DialogueProductPreviewSupervisor::InvalidConfiguration)
    exit 4
  end
  raise
end
# Aggregate status only. A successful traversal is not a completed job
# queue or a health guarantee. Cursor is stored in the private directory.
puts JSON.generate(status: report.status, pages: report.pages, counts: report.counts,
  more_work: !report.next_cursor.nil?, paid_authorized: false, send_authorized: false)
exit(report.status == :sweep_complete ? 0 : 2)
