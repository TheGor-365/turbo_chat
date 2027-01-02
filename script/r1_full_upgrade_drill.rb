# frozen_string_literal: true

# R1 synthetic full-chain rehearsal only. Source of the starting version:
# the last recorded deployed Git tree 577a919a, NOT its stale db/schema.rb.
# This does not inspect or assert the actual production database schema.
require "digest"
require "json"

database = "turbo_chat_r1_drill"
abort "R1 drill refused: requires dedicated GitHub Actions test database" unless
  ENV["GITHUB_ACTIONS"] == "true" && ENV["RAILS_ENV"] == "test" &&
  ENV["R1_DRILL_DB"] == database &&
  ENV["DATABASE_URL"] == "postgresql://postgres:postgres@localhost:5432/#{database}" &&
  ENV["RUNNER_TEMP"]&.start_with?("/")

require_relative "../config/environment"

class R1FullUpgradeDrill
  BASE_VERSION = "20261118210000"
  NEW_VERSIONS = %w[20261124220000 20261125200000 20261125210000
    20261129210000 20261203140000 20261205150000 20261209200000 20261209210000 20261209220000 20261210220000 20261210230000 20261210233000 20261210234500 20261211130000 20261211150000 20261211200000 20261211210000 20261212140000 20261212170000 20261212180000 20261212190000 20261212200000 20261224120000 20261224130000 20261225130000 20261225140000 20261226120000 20261226160000 20261226180000 20261226190000 20261226200000 20261227160000 20261227170000 20261230190000 20270102120000].freeze
  LIVE_RESPONSE_VERSION = "20261225140000"
  LIVE_INTENT_VERSION = "20261225130000"
  LIVE_CLAIM_VERSION = "20261224130000"
  LIVE_GRANT_VERSION = "20261224120000"
  PROVIDER_PROFILE_VERSION = "20261212200000"
  PROVIDER_PROFILE_TABLE = "ai_dialogue_provider_profiles"
  OWNER_PROPOSAL_VERSION = "20261226190000"
  OWNER_PROPOSAL_TABLE = "ai_dialogue_live_owner_proposals"
  HANDOFF_VERSION = "20261226200000"
  HANDOFF_TABLE = "ai_dialogue_live_operator_handoffs"
  SEND_DECISION_VERSION = "20261227160000"
  SEND_DECISION_TABLE = "ai_dialogue_live_send_decisions"
  LIVE_REPLY_VERSION = "20261227170000"
  PAID_PERIOD_VERSION = "20261230190000"
  PAID_PERIOD_TABLE = "ai_dialogue_paid_periods"
  PAID_GRANT_VERSION = "20261212190000"
  PAID_GRANT_TABLE = "ai_dialogue_paid_grant_events"
  PRODUCT_TEST_DISPATCH_INTENT_VERSION = "20261212180000"
  PRODUCT_USAGE_BINDING_VERSION = "20261212170000"
  RESULT_BINDING_VERSION = "20261212140000"
  INTAKE_BINDING_VERSION = "20261211210000"
  ACTIVATION_VERSION = "20261211200000"
  ACTIVATION_TABLE = "ai_dialogue_intake_activation_events"
  PUBLICATION_VERSION = "20261211150000"
  REVOCATION_VERSION = "20261211130000"
  REVOCATION_TABLE = "revoked_login_sessions"
  TRANSPORT_VERSION = "20261210234500"
  TRANSPORT_TABLE = "ai_dialogue_owner_transport_events"
  RECEIPT_VERSION = "20261210233000"
  RECEIPT_TABLE = "ai_dialogue_owner_receipts"
  ATTRIBUTION_VERSION = "20261210230000"
  SOURCE_VERSION = "20261210220000"
  JOURNAL_VERSION = "20261209220000"
  JOURNAL_TABLES = %w[ai_dialogue_simulations ai_dialogue_simulation_events].freeze
  CONFIG_VERSION = "20261209210000"
  DIALOGUE_VERSION = "20261209200000"
  DIALOGUE_TABLES = %w[ai_dialogue_policy_revisions ai_dialogue_consent_events].freeze
  NEW_TABLES = %w[ai_room_shared_writing_preferences ai_personal_enablements
    ai_room_custom_writing_preferences ai_knowledge_assets].concat(DIALOGUE_TABLES, JOURNAL_TABLES, [RECEIPT_TABLE, TRANSPORT_TABLE, ACTIVATION_TABLE, PAID_GRANT_TABLE, PROVIDER_PROFILE_TABLE, OWNER_PROPOSAL_TABLE, HANDOFF_TABLE, SEND_DECISION_TABLE, PAID_PERIOD_TABLE, "guest_visits"]).freeze
  OLD_TABLES = %w[users rooms participants messages ai_account_writing_preferences
    ai_room_writing_preferences ai_room_context_consents room_ai_instruction_revisions
    ai_usage_reservations].freeze

  def initialize(database)
    @db = ActiveRecord::Base.connection
    check!(Rails.env.test? && @db.select_value("SELECT current_database()") == database,
      "incorrect database")
    check!(@db.select_value("SHOW server_version_num").to_i.between?(180_000, 189_999),
      "expected PostgreSQL 18")
    @manifest = File.join(ENV.fetch("RUNNER_TEMP"), "#{database}_baseline.json")
  end

  def run(stage)
    case stage
    when "seed" then seed!
    when "verify_up" then verify_up!
    when "verify_owner_proposals_down" then verify_up!(owner_proposals: false)
    when "verify_owner_handoffs_down" then verify_up!(owner_handoffs: false)
    when "verify_send_decisions_down" then verify_up!(send_decisions: false)
    when "verify_paid_period_down" then verify_up!(paid_period: false)
    when "verify_live_reply_down" then verify_up!(live_reply: false)
    when "verify_retention_down" then verify_up!(retention: false)
    when "verify_live_settlement_down" then verify_up!(live_settlement: false)
    when "verify_tls_evidence_down" then verify_up!(tls_evidence: false)
    when "verify_live_response_down" then verify_up!(live_response: false)
    when "verify_live_intent_down" then verify_up!(live_intent: false)
    when "verify_live_claim_down" then verify_up!(live_claim: false)
    when "verify_live_grant_down" then verify_up!(live_grant: false)
    when "verify_provider_profile_down" then verify_up!(provider_profile: false)
    when "verify_paid_grant_down" then verify_up!(paid_grant: false)
    when "verify_product_test_dispatch_intent_down" then verify_up!(product_test_dispatch_intent: false)
    when "verify_product_usage_binding_down" then verify_up!(product_usage_binding: false)
    when "verify_result_binding_down" then verify_up!(result_binding: false)
    when "verify_intake_binding_down" then verify_up!(intake_binding: false)
    when "verify_activation_down" then verify_up!(activation: false)
    when "verify_publication_down" then verify_up!(publication: false)
    when "verify_revocation_down" then verify_up!(revocation: false)
    when "verify_transport_down" then verify_up!(transport: false, revocation: false)
    when "verify_receipt_down" then verify_up!(receipts: false, transport: false, revocation: false)
    when "verify_dialogue_down" then verify_up!(dialogue: false, configuration: false, journal: false, source_version: false, attribution: false, receipts: false, transport: false, revocation: false)
    when "verify_configuration_down" then verify_up!(configuration: false, journal: false, source_version: false, attribution: false, receipts: false, transport: false, revocation: false)
    when "verify_journal_down" then verify_up!(journal: false, source_version: false, attribution: false, receipts: false, transport: false, revocation: false)
    when "verify_source_version_down" then verify_up!(source_version: false, attribution: false, receipts: false, transport: false, revocation: false)
    when "verify_attribution_down" then verify_up!(attribution: false, receipts: false, transport: false, revocation: false)
    else abort "Unknown R1 drill stage"
    end
    puts "R1_FULL_UPGRADE_DRILL #{stage} PASS"
  end

  private

  def check!(condition, reason)
    abort "R1 full upgrade FAIL: #{reason}" unless condition
  end

  def versions
    @db.select_values("SELECT version FROM schema_migrations ORDER BY version")
  end

  def columns(table)
    @db.columns(table).map(&:name)
  end

  def baseline(schema)
    schema.to_h do |table, names|
      check!(OLD_TABLES.include?(table), "unexpected historical table")
      check!((names - columns(table)).empty?, "missing old column in #{table}")
      source = Arel::Table.new(table)
      snapshot = source.project(*names.map { |name| source[name] }).order(source[:id])
      # Keep PostgreSQL row serialization and the historical column order;
      # Arel quotes identifiers without interpolating SQL strings.
      query = Arel::SelectManager.new.from(snapshot.as("snapshot"))
        .project(Arel.sql("row_to_json(snapshot)::text"))
      rows = @db.select_values(query)
      [table, { "count" => rows.size, "sha256" => Digest::SHA256.hexdigest(JSON.generate(rows)) }]
    end
  end

  def seed!
    check!(versions.last == BASE_VERSION && (versions & NEW_VERSIONS).empty?, "wrong starting migrations")
    check!(OLD_TABLES.all? { |table| @db.table_exists?(table) }, "old schema incomplete")
    check!(NEW_TABLES.none? { |table| @db.table_exists?(table) }, "new tables already present")
    check!(!columns("messages").include?("origin") &&
      !columns("ai_usage_reservations").include?("operation_fingerprint"), "new columns already present")

    owner = User.create!(email: "r1-drill-owner@example.test", password: "synthetic-password-123")
    peer = User.create!(email: "r1-drill-peer@example.test", password: "synthetic-password-123")
    room = Room.create!(name: "R1 isolated migration drill", kind: "private_group", is_private: true, owner: owner)
    room.participants.create!(user: owner, group_role: "owner")
    room.participants.create!(user: peer, group_role: "member")
    first = room.messages.create!(user: owner,
      body: "Staging checkout has two validation cases; production and USD 1,200 are not approved.", ai_assisted: false)
    room.messages.create!(user: peer, reply_to: first,
      body: "Please send redacted reproduction steps before discussing implementation.", ai_assisted: true)
    attrs = {profile_id: "universal", writing_style: "polish_clarity", tone: "neutral"}
    AiAccountWritingPreference.create!(user: peer, **attrs, language: "es")
    AiRoomWritingPreference.create!(room: room, user: peer, **attrs, language: "hy")
    AiRoomContextConsent.find_or_initialize_by(room: room, user: peer).grant!
    RoomAiInstructionRevision.create!(room: room, editor: owner, revision_number: 1,
      content: "Preserve negations and ask for redacted steps; never agree to unapproved dates.")

    # Bypass only current application model validation for historical schema
    # seeding; actual database constraints still apply. Never use the ledger
    # or a generation service, which would be a reservation operation.
    historical = Class.new(ActiveRecord::Base) do
      self.table_name = "ai_usage_reservations"
    end
    day = Date.new(2026, 11, 23)
    now = Time.utc(2026, 11, 23, 12)
    base = {user_id: peer.id, room_id: room.id, purpose: "beautify",
      reserved_ticks: 1_000_000_000, day_utc: day, month_utc: day.beginning_of_month,
      created_at: now, updated_at: now}
    historical.create!(**base, request_key_hash: "a" * 64, state: "settled",
      allocated_ticks: 7_268_500, actual_ticks: 7_268_500, settled_at: now)
    historical.create!(**base, request_key_hash: "b" * 64, state: "uncertain",
      allocated_ticks: 1_000_000_000, uncertain_at: now)
    historical.create!(**base, request_key_hash: "c" * 64, state: "reserved",
      allocated_ticks: 1_000_000_000)

    schema = OLD_TABLES.to_h { |table| [table, columns(table)] }
    File.write(@manifest, JSON.generate("versions" => versions, "columns" => schema,
      "rows" => baseline(schema)))
    File.chmod(0o600, @manifest)
  end

  def verify_up!(dialogue: true, configuration: true, journal: true, source_version: true, attribution: true, receipts: true, transport: true, revocation: true, publication: revocation, activation: publication, intake_binding: activation, result_binding: intake_binding, product_usage_binding: result_binding, product_test_dispatch_intent: product_usage_binding, paid_grant: product_test_dispatch_intent, provider_profile: paid_grant, live_grant: provider_profile, live_claim: live_grant, live_intent: live_claim, live_response: live_intent, tls_evidence: live_response, live_settlement: tls_evidence, retention: live_settlement, owner_proposals: retention, owner_handoffs: owner_proposals, send_decisions: owner_handoffs, live_reply: send_decisions, paid_period: live_reply)
    saved = JSON.parse(File.read(@manifest))
    expected_versions = NEW_VERSIONS - (configuration ? [] : [CONFIG_VERSION]) -
      (dialogue ? [] : [DIALOGUE_VERSION]) - (journal ? [] : [JOURNAL_VERSION]) -
      (source_version ? [] : [SOURCE_VERSION]) - (attribution ? [] : [ATTRIBUTION_VERSION]) - (receipts ? [] : [RECEIPT_VERSION]) - (transport ? [] : [TRANSPORT_VERSION]) - (revocation ? [] : [REVOCATION_VERSION]) - (publication ? [] : [PUBLICATION_VERSION]) - (activation ? [] : [ACTIVATION_VERSION]) - (intake_binding ? [] : [INTAKE_BINDING_VERSION]) - (result_binding ? [] : [RESULT_BINDING_VERSION]) - (product_usage_binding ? [] : [PRODUCT_USAGE_BINDING_VERSION]) - (product_test_dispatch_intent ? [] : [PRODUCT_TEST_DISPATCH_INTENT_VERSION]) - (paid_grant ? [] : [PAID_GRANT_VERSION]) - (provider_profile ? [] : [PROVIDER_PROFILE_VERSION]) - (live_grant ? [] : [LIVE_GRANT_VERSION]) - (live_claim ? [] : [LIVE_CLAIM_VERSION]) - (live_intent ? [] : [LIVE_INTENT_VERSION]) - (live_response ? [] : [LIVE_RESPONSE_VERSION]) - (tls_evidence ? [] : ["20261226120000"]) - (live_settlement ? [] : ["20261226160000"]) - (retention ? [] : ["20261226180000"]) - (owner_proposals ? [] : [OWNER_PROPOSAL_VERSION]) - (owner_handoffs ? [] : [HANDOFF_VERSION]) - (send_decisions ? [] : [SEND_DECISION_VERSION]) - (live_reply ? [] : [LIVE_REPLY_VERSION]) - (paid_period ? [] : [PAID_PERIOD_VERSION, "20270102120000"])
    expected_tables = NEW_TABLES - (dialogue ? [] : DIALOGUE_TABLES) - (journal ? [] : JOURNAL_TABLES) - (receipts ? [] : [RECEIPT_TABLE]) - (transport ? [] : [TRANSPORT_TABLE]) - (activation ? [] : [ACTIVATION_TABLE]) - (paid_grant ? [] : [PAID_GRANT_TABLE]) - (provider_profile ? [] : [PROVIDER_PROFILE_TABLE]) - (owner_proposals ? [] : [OWNER_PROPOSAL_TABLE]) - (owner_handoffs ? [] : [HANDOFF_TABLE]) - (send_decisions ? [] : [SEND_DECISION_TABLE]) - (paid_period ? [] : [PAID_PERIOD_TABLE, "guest_visits"])
    check!(versions == (saved.fetch("versions") + expected_versions).sort, "unexpected migration chain")
    check!(@db.table_exists?(REVOCATION_TABLE) == revocation, "unexpected logout revocation table")
    if revocation
      check!(@db.indexes(REVOCATION_TABLE).any? { |index| index.unique && index.columns == ["session_digest"] },
        "revoked session digest uniqueness missing")
      check!(@db.foreign_keys(REVOCATION_TABLE).any? { |key| key.to_table == "users" && key.on_delete == :cascade },
        "revoked session user cascade missing")
    end
    check!(baseline(saved.fetch("columns")) == saved.fetch("rows"), "historical rows changed")
    expected_tables.each do |table|
      check!(@db.table_exists?(table), "missing #{table}")
      check!(@db.select_value("SELECT COUNT(*) FROM #{@db.quote_table_name(table)}").to_i.zero?,
        "unexpected historical backfill in #{table}")
    end
    check!(@db.table_exists?(PAID_PERIOD_TABLE) == paid_period, "unexpected paid period table")
    check!(@db.table_exists?("guest_visits") == paid_period, "unexpected guest visits table")
    if paid_period
      checks = @db.check_constraints(PAID_PERIOD_TABLE).map(&:name)
      check!((%w[paid_period_evidence paid_period_time paid_period_bounds] - checks).empty?, "paid period constraints missing")
      indexes = @db.indexes(PAID_PERIOD_TABLE)
      check!(%w[idx_paid_period_owner_once idx_paid_period_reference_once idx_paid_period_evidence_once].all? do |name|
        indexes.any? { |idx| idx.name == name && idx.unique }
      end, "paid period uniqueness missing")
    end
    [PAID_GRANT_TABLE, "ai_usage_reservations"].each do |table|
      next unless @db.table_exists?(table)
      check!(columns(table).include?("paid_period_id") == paid_period, "unexpected paid period binding")
      if paid_period
        check!(@db.select_value("SELECT COUNT(*) FROM #{@db.quote_table_name(table)} WHERE paid_period_id IS NOT NULL").to_i.zero?,
          "fabricated historical paid period")
      end
    end
    check!(@db.table_exists?(OWNER_PROPOSAL_TABLE) == owner_proposals, "unexpected live owner proposal table")
    check!(@db.table_exists?(HANDOFF_TABLE) == owner_handoffs, "unexpected live operator handoff table")
    check!(@db.table_exists?(SEND_DECISION_TABLE) == send_decisions, "unexpected live Send decision table")
    if send_decisions
      checks = @db.check_constraints(SEND_DECISION_TABLE).map(&:name)
      check!((%w[live_send_decision_predecessor live_send_decision_hmacs] - checks).empty?,
        "live Send decision constraints missing")
      check!(@db.indexes(SEND_DECISION_TABLE).any? { |index| index.name == "idx_live_send_decision_kind" && index.unique },
        "live Send decision uniqueness missing")
      check!(@db.foreign_keys(SEND_DECISION_TABLE).any? { |key| key.to_table == OWNER_PROPOSAL_TABLE && key.on_delete == :cascade },
        "live Send decision proposal binding missing")
    end
    if owner_handoffs
      checks = @db.check_constraints(HANDOFF_TABLE).map(&:name)
      required = %w[live_operator_handoff_revision live_operator_handoff_hmacs
        live_operator_handoff_reason live_operator_handoff_status live_operator_handoff_ack_time]
      check!((required - checks).empty?, "live operator handoff constraints missing")
      indexes = @db.indexes(HANDOFF_TABLE)
      check!(%w[idx_live_operator_handoff_run idx_live_operator_handoff_reservation].all? do |name|
        indexes.any? { |index| index.name == name && index.unique }
      end, "live operator handoff uniqueness missing")
      check!(indexes.any? { |index| index.name == "idx_live_operator_handoff_inbox" },
        "live operator handoff inbox index missing")
    end
    if owner_proposals
      checks = @db.check_constraints(OWNER_PROPOSAL_TABLE).map(&:name)
      required = %w[live_owner_proposal_revisions live_owner_proposal_hmacs
        live_owner_proposal_candidate_size live_owner_proposal_status live_owner_proposal_review_time]
      check!((required - checks).empty?, "live owner proposal constraints missing")
      indexes = @db.indexes(OWNER_PROPOSAL_TABLE)
      check!(%w[idx_live_owner_proposal_run idx_live_owner_proposal_reservation].all? do |name|
        indexes.any? { |index| index.name == name && index.unique }
      end, "live owner proposal uniqueness missing")
      check!(indexes.any? { |index| index.name == "idx_live_owner_proposal_inbox" },
        "live owner proposal inbox index missing")
    end
    check!(@db.table_exists?(PROVIDER_PROFILE_TABLE) == provider_profile, "unexpected provider profile table")
    if provider_profile
      checks = @db.check_constraints(PROVIDER_PROFILE_TABLE).map(&:name)
      required = %w[dialogue_provider_profile_identity dialogue_provider_profile_zdr
        dialogue_provider_profile_fingerprints dialogue_provider_profile_identifiers
        dialogue_provider_profile_snapshot_shape dialogue_provider_profile_expiry]
      check!((required - checks).empty?, "provider profile constraints missing")
      indexes = @db.indexes(PROVIDER_PROFILE_TABLE)
      check!(indexes.any? { |index| index.name == "idx_dialogue_provider_profile_fingerprint" && index.unique },
        "provider profile fingerprint uniqueness missing")
      check!(@db.columns(PROVIDER_PROFILE_TABLE).find { |column| column.name == "credential_fingerprint" }.default.nil?,
        "provider credential fingerprint must have no default")
    end
    check!(@db.table_exists?(PAID_GRANT_TABLE) == paid_grant, "unexpected paid grant table")
    if paid_grant
      checks = @db.check_constraints(PAID_GRANT_TABLE).map(&:name)
      origin_check = live_grant ? "dialogue_paid_grant_origin" : "dialogue_paid_grant_rehearsal_only"
      check!((%w[dialogue_paid_grant_identity dialogue_paid_grant_bounds] + [origin_check] - checks).empty?,
        "paid grant constraints missing")
      indexes = @db.indexes(PAID_GRANT_TABLE)
      check!(%w[idx_dialogue_paid_grant_root idx_dialogue_paid_grant_successor].all? { |name| indexes.any? { |idx| idx.name == name && idx.unique } },
        "paid grant history uniqueness missing")
      check!(@db.columns(PAID_GRANT_TABLE).find { |col| col.name == "granted" }.default.nil?,
        "paid grant must have no implicit decision")
    end
    if activation
      check!(@db.indexes(ACTIVATION_TABLE).any? { |index| index.name == "idx_dialogue_intake_activation_history" &&
        index.columns == %w[ai_dialogue_policy_revision_id id] }, "intake activation history index missing")
      check!(@db.check_constraints(ACTIVATION_TABLE).any? { |constraint|
        constraint.name == "dialogue_intake_activation_consent"
      }, "intake activation consent constraint missing")
      check!(@db.foreign_keys(ACTIVATION_TABLE).any? { |key| key.to_table == DIALOGUE_TABLES.first && key.on_delete == :cascade },
        "intake activation policy cascade missing")
      check!(@db.columns(ACTIVATION_TABLE).find { |column| column.name == "enabled" }.default.nil?,
        "activation must never have an implicit enabled default")
    else
      check!(!@db.table_exists?(ACTIVATION_TABLE), "intake activation rollback left table")
    end
    if transport
      check!(@db.indexes(TRANSPORT_TABLE).any? { |index| index.name == "idx_owner_transport_sequence" && index.unique &&
        index.columns == %w[ai_dialogue_owner_receipt_id sequence] }, "transport sequence uniqueness missing")
      checks = @db.check_constraints(TRANSPORT_TABLE).map(&:name)
      check!((%w[owner_transport_sequence_bound owner_transport_event_allowed] - checks).empty?,
        "transport constraints missing")
      check!(@db.foreign_keys(TRANSPORT_TABLE).any? { |key| key.to_table == RECEIPT_TABLE && key.on_delete == :cascade },
        "transport receipt cascade missing")
    else
      check!(!@db.table_exists?(TRANSPORT_TABLE), "transport rollback left table")
    end
    if receipts
      indexes = @db.indexes(RECEIPT_TABLE)
      check!(%w[idx_dialogue_receipt_policy idx_dialogue_receipt_event].all? { |name|
        indexes.any? { |index| index.name == name && index.unique }
      }, "receipt uniqueness missing")
      check!(@db.check_constraints(RECEIPT_TABLE).any? { |c| c.name == "dialogue_receipt_exact_source" },
        "receipt exact source constraint missing")
      check!(%w[ai_dialogue_policy_revisions ai_dialogue_simulation_events].all? { |table|
        @db.foreign_keys(RECEIPT_TABLE).any? { |key| key.to_table == table && key.on_delete == :cascade }
      }, "receipt source cascade missing")
    else
      check!(!@db.table_exists?(RECEIPT_TABLE), "receipt rollback left table")
    end
    if journal
      runs, events = JOURNAL_TABLES
      %w[live_send_decision_id live_reply_message_id live_reply_hmac].each do |column|
        check!(columns(events).include?(column) == live_reply, "unexpected live reply binding #{column}")
      end
      check!(@db.check_constraints(events).any? { |constraint| constraint.name == "dialogue_live_reply_binding" } == live_reply,
        "unexpected live reply constraint")
      if live_reply
        check!(%w[idx_dialogue_live_reply_message idx_dialogue_live_reply_decision].all? do |name|
          @db.indexes(events).any? { |index| index.name == name && index.unique && index.where.present? }
        end, "live reply uniqueness missing")
        check!(@db.select_value("SELECT COUNT(*) FROM ai_dialogue_simulation_events WHERE live_reply_message_id IS NOT NULL OR live_send_decision_id IS NOT NULL OR live_reply_hmac IS NOT NULL").to_i.zero?,
          "fabricated historical live reply")
      end
      check!(columns(events).include?("product_evidence_fingerprint") == result_binding, "unexpected product result binding")
      if result_binding
        column = @db.columns(events).find { |c| c.name == "product_evidence_fingerprint" }
        check!(column.null && column.default.nil? && column.limit == 64, "unsafe product result binding column")
        check!(@db.check_constraints(events).any? { |c| c.name == "dialogue_product_result_evidence" },
          "product result evidence constraint missing")
        check!(@db.select_value("SELECT COUNT(*) FROM ai_dialogue_simulation_events WHERE product_evidence_fingerprint IS NOT NULL").to_i.zero?,
          "fabricated historical product result")
      end
      check!(columns(runs).include?("activation_event_id") == intake_binding, "unexpected intake activation binding")
      if intake_binding
        check!(@db.select_value("SELECT COUNT(*) FROM ai_dialogue_simulations WHERE activation_event_id IS NOT NULL").to_i.zero?,
          "fabricated historical intake authorization")
        check!(@db.check_constraints(runs).any? { |constraint| constraint.name == "dialogue_simulation_activation_identity" },
          "intake activation identity constraint missing")
      end
      check!(columns(runs).include?("source_version") == source_version, "unexpected source version column")
      if source_version
        check!(@db.check_constraints(runs).any? { |constraint| constraint.name == "dialogue_simulation_source_version" },
          "source version constraint missing")
      end
      check!(@db.indexes(runs).any? { |index| index.name == "idx_dialogue_simulation_source" && index.unique },
        "simulation source uniqueness missing")
      check!(@db.indexes(events).any? { |index| index.name == "idx_dialogue_simulation_sequence" && index.unique },
        "simulation sequence uniqueness missing")
      check!(@db.foreign_keys(events).any? { |key| key.to_table == runs && key.on_delete == :cascade },
        "simulation event cascade missing")
    else
      check!(JOURNAL_TABLES.none? { |table| @db.table_exists?(table) }, "journal rollback left tables")
    end
    if dialogue
      verify_dialogue_constraints!
      check!(columns(DIALOGUE_TABLES.first).include?("publication_origin") == publication,
        "unexpected dialogue publication origin column")
      if publication
        origin = @db.columns(DIALOGUE_TABLES.first).find { |column| column.name == "publication_origin" }
        check!(origin.default == "unclassified" && !origin.null, "unsafe publication default")
        check!(@db.check_constraints(DIALOGUE_TABLES.first).any? { |constraint|
          constraint.name == "dialogue_policy_publication_origin"
        }, "publication constraint missing")
      end
      check!(columns(DIALOGUE_TABLES.first).include?("configuration") == configuration,
        "unexpected dialogue configuration column")
      if configuration
        check!(@db.check_constraints(DIALOGUE_TABLES.first).any? { |constraint|
          constraint.name == "dialogue_policy_configuration_shape"
        }, "dialogue configuration constraint missing")
      end
    else
      check!(DIALOGUE_TABLES.none? { |table| @db.table_exists?(table) },
        "dialogue rollback left tables")
    end
    check!(columns("ai_usage_reservations").include?("live_response_retention") == retention, "unexpected retention column")
    check!(@db.check_constraints("ai_usage_reservations").any? { |c|
      c.name == "usage_live_response_retention"
    } == retention, "unexpected retention constraint")
    intent = @db.check_constraints("ai_usage_reservations").find { |c| c.name == "usage_live_dispatch_intent" }
    check!(!!intent&.expression&.include?("live_response_cost_ticks") == live_settlement,
      "unexpected live settlement constraint")
    %w[live_tls_peer_sha256 live_tls_body_hmac live_tls_exchange_hmac].each do |name|
      check!(columns("ai_usage_reservations").include?(name) == tls_evidence, "unexpected TLS column #{name}")
    end
    check!(@db.indexes("ai_usage_reservations").any? { |idx|
      idx.name == "idx_usage_unique_native_response" && idx.unique && idx.where.present?
    } == tls_evidence, "unexpected response replay index")
    check!(@db.check_constraints("ai_usage_reservations").any? { |c|
      c.name == "usage_live_tls_evidence"
    } == tls_evidence, "unexpected TLS evidence constraint")
    %w[live_response_observed_at live_response_origin live_response_status live_response_receipt_hmac live_provider_response_id_hmac live_structured_response_hmac live_response_input_tokens live_response_output_tokens live_response_cost_ticks].each do |name|
      check!(columns("ai_usage_reservations").include?(name) == live_response, "unexpected live response column #{name}")
      if live_response
        column = @db.columns("ai_usage_reservations").find { |c| c.name == name }
        check!(column.null && column.default.nil?, "unsafe live response default")
      end
    end
    if live_response
      check!(@db.check_constraints("ai_usage_reservations").any? { |c| c.name == "usage_live_response_observation" },
        "live response observation constraint missing")
      check!(@db.select_value("SELECT COUNT(*) FROM ai_usage_reservations WHERE live_response_observed_at IS NOT NULL").to_i.zero?,
        "fabricated historical live response")
    end
    %w[live_dispatch_intent_at live_dispatch_request_hmac live_dispatch_evidence_fingerprint].each do |name|
      check!(columns("ai_usage_reservations").include?(name) == live_intent, "unexpected live intent column #{name}")
      if live_intent
        column = @db.columns("ai_usage_reservations").find { |c| c.name == name }
        check!(column.null && column.default.nil?, "unsafe live intent default")
      end
    end
    if live_intent
      check!(@db.check_constraints("ai_usage_reservations").any? { |c| c.name == "usage_live_dispatch_intent" },
        "live intent constraint missing")
      check!(@db.select_value("SELECT COUNT(*) FROM ai_usage_reservations WHERE live_dispatch_intent_at IS NOT NULL").to_i.zero?,
        "fabricated historical live intent")
    end
    check!(columns("ai_usage_reservations").include?("live_paid_grant_event_id") == live_claim,
      "unexpected live paid grant attribution")
    if live_claim
      column = @db.columns("ai_usage_reservations").find { |c| c.name == "live_paid_grant_event_id" }
      check!(column.null && column.default.nil?, "unsafe live claim default")
      check!(@db.check_constraints("ai_usage_reservations").any? { |c| c.name == "usage_live_paid_grant_binding" },
        "live claim constraint missing")
      check!(@db.indexes("ai_usage_reservations").any? { |idx| idx.name == "idx_usage_live_paid_grant" },
        "live claim index missing")
      check!(@db.select_value("SELECT COUNT(*) FROM ai_usage_reservations WHERE live_paid_grant_event_id IS NOT NULL").to_i.zero?,
        "fabricated historical live claim")
    end
    check!(columns("ai_usage_reservations").include?("product_test_dispatch_intent_at") == product_test_dispatch_intent,
      "unexpected product test dispatch intent")
    if product_test_dispatch_intent
      column = @db.columns("ai_usage_reservations").find { |c| c.name == "product_test_dispatch_intent_at" }
      check!(column.null && column.default.nil?, "unsafe product test intent default")
      check!(@db.check_constraints("ai_usage_reservations").any? { |c| c.name == "usage_product_test_dispatch_intent" },
        "product test dispatch constraint missing")
      check!(@db.select_value("SELECT COUNT(*) FROM ai_usage_reservations WHERE product_test_dispatch_intent_at IS NOT NULL").to_i.zero?,
        "fabricated historical dispatch intent")
    end
    check!(columns("ai_usage_reservations").include?("product_evidence_fingerprint") == product_usage_binding,
      "unexpected product usage binding column")
    if product_usage_binding
      column = @db.columns("ai_usage_reservations").find { |c| c.name == "product_evidence_fingerprint" }
      check!(column.null && column.default.nil? && column.limit == 64, "unsafe product usage binding")
      check!(@db.check_constraints("ai_usage_reservations").any? { |c| c.name == "usage_product_evidence_binding" },
        "product usage binding constraint missing")
      check!(@db.select_value("SELECT COUNT(*) FROM ai_usage_reservations WHERE product_evidence_fingerprint IS NOT NULL").to_i.zero?,
        "fabricated historical product claim")
    end
    check!(columns("ai_usage_reservations").include?("dialogue_simulation_id") == attribution,
      "unexpected dialogue attribution column")
    if attribution
      check!(@db.select_value("SELECT COUNT(*) FROM ai_usage_reservations WHERE dialogue_simulation_id IS NOT NULL").to_i.zero?,
        "fabricated historical dialogue attribution")
      check!(@db.indexes("ai_usage_reservations").any? { |index|
        index.name == "idx_usage_dialogue_simulation" && index.unique
      }, "dialogue attribution uniqueness missing")
      check!(@db.check_constraints("ai_usage_reservations").any? { |constraint|
        constraint.name == "usage_dialogue_attribution"
      }, "dialogue attribution constraint missing")
    end
    check!(columns("messages").include?("origin") &&
      @db.select_value("SELECT COUNT(*) FROM messages WHERE origin IS NOT NULL").to_i.zero?,
      "fabricated historical origin")
    check!(columns("ai_usage_reservations").include?("operation_fingerprint") &&
      @db.select_value("SELECT COUNT(*) FROM ai_usage_reservations WHERE operation_fingerprint IS NOT NULL").to_i.zero?,
      "fabricated historical operation fingerprint")
    check!(@db.indexes("ai_usage_reservations").any? { |index|
      index.name == "index_ai_usage_reservations_operation_cooldown" &&
        index.columns == %w[user_id operation_fingerprint created_at]
    }, "operation cooldown index missing")
    check!(@db.check_constraints("messages").any? { |constraint|
      constraint.name == "messages_origin_consistent"
    }, "origin constraint missing")
    check!(@db.select_value("SELECT COUNT(*) FROM ai_usage_reservations WHERE state IN ('reserved','uncertain') AND actual_ticks IS NULL AND allocated_ticks = reserved_ticks").to_i == 2,
      "historical holds not retained")
  end

  def verify_dialogue_constraints!
    policies, events = DIALOGUE_TABLES
    check!(@db.indexes(policies).any? { |index|
      index.name == "idx_dialogue_policy_revision" && index.unique &&
        index.columns == %w[room_id user_id revision]
    }, "dialogue revision uniqueness missing")
    checks = @db.check_constraints(policies).map(&:name)
    check!((%w[dialogue_policy_mode_revision dialogue_policy_active_bounds] - checks).empty?,
      "dialogue policy constraints missing")
    check!(@db.indexes(events).any? { |index|
      index.name == "idx_dialogue_consent_history" &&
        index.columns == %w[ai_dialogue_policy_revision_id id]
    }, "dialogue consent history index missing")
    check!(@db.foreign_keys(events).any? { |key|
      key.to_table == policies && key.column == "ai_dialogue_policy_revision_id" &&
        key.on_delete == :cascade
    }, "dialogue consent policy cascade missing")
  end
end

R1FullUpgradeDrill.new(database).run(ARGV.fetch(0))
