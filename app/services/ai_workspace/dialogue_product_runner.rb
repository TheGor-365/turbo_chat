# frozen_string_literal: true

module AiWorkspace
  # C2-READY-04b.6b.1: bounded process entry contract, not a scheduler.
  # PostgreSQL journal is the work source. A supervisor may retain the
  # returned traversal cursor; losing it cannot lose committed work.
  # No claim that a cursor or heartbeat survives a supervisor crash.
  class DialogueProductRunner
    MAX_PAGES = 16
    PREVIEW_DATABASE = /\Aturbo_chat_(?:test(?:[-_]\d+)?|product_preview|dia3_process_drill)\z/
    STATUSES = %i[blocked retired awaiting_review checked deferred progress].freeze
    Report = Struct.new(:status, :pages, :counts, :next_cursor, keyword_init: true) do
      def paid_authorized? = false
      def send_authorized? = false
    end

    def run!(expected_database:, confirmed:, max_pages: MAX_PAGES,
        page_limit: DialogueProductCycle::MAX_SCOPES, cursor: nil)
      raise Errors::Unauthorized unless (Rails.env.test? || Rails.env.development?) && confirmed == true
      invalid! unless expected_database.instance_of?(String) && PREVIEW_DATABASE.match?(expected_database) &&
        max_pages.instance_of?(Integer) && max_pages.between?(1, MAX_PAGES) &&
        page_limit.instance_of?(Integer) && page_limit.between?(1, DialogueProductCycle::MAX_SCOPES) &&
        (cursor.nil? || (cursor.instance_of?(Array) && cursor.size == 2 &&
          cursor.all? { |id| id.instance_of?(Integer) && id.between?(1, 9_007_199_254_740_991) }))
      preflight!(expected_database: expected_database, confirmed: confirmed)

      counts = STATUSES.to_h { |status| [status, 0] }
      pages = 0
      cycle = DialogueProductCycle.new
      max_pages.times do
        page = cycle.run_page!(limit: page_limit, cursor: cursor)
        pages += 1
        page.outcomes.each { |outcome| counts[outcome.status] += 1 }
        cursor = page.next_cursor
        break unless cursor
      end

      Report.new(status: cursor ? :page_limit : :sweep_complete, pages: pages,
        counts: counts.freeze, next_cursor: cursor&.dup&.freeze).freeze
    end

    # The checkpoint wrapper must validate the actual DB before touching
    # its separate operator-owned state directory.
    def preflight!(expected_database:, confirmed:)
      raise Errors::Unauthorized unless (Rails.env.test? || Rails.env.development?) && confirmed == true
      invalid! unless expected_database.instance_of?(String) && PREVIEW_DATABASE.match?(expected_database)
      verify_database!(expected_database)
    end

    private

    def verify_database!(expected_database)
      ActiveRecord::Base.connection_pool.with_connection do |db|
        invalid! unless db.adapter_name == "PostgreSQL" &&
          db.select_value("SELECT current_database()") == expected_database &&
          db.select_value("SELECT pg_is_in_recovery()") == false &&
          db.data_source_exists?("ai_dialogue_policy_revisions") &&
          db.data_source_exists?("ai_dialogue_intake_activation_events") &&
          db.data_source_exists?("ai_dialogue_simulations") &&
          db.data_source_exists?("ai_dialogue_simulation_events") &&
          db.column_exists?("ai_dialogue_simulations", :activation_event_id) &&
          db.column_exists?("ai_dialogue_simulation_events", :product_evidence_fingerprint)
      end
    end

    def invalid!
      raise Errors::InvalidSelection, "Invalid product preview runner configuration."
    end
  end
end
