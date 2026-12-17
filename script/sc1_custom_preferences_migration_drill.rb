# frozen_string_literal: true

# Synthetic-only upgrade/rollback/re-upgrade. Never run on owner data.
require "digest"
require "json"
require_relative "../config/environment"

class Sc1CustomPreferencesMigrationDrill
  NEW_TABLE = "ai_room_custom_writing_preferences"
  BASELINE_TABLES = %w[users rooms participants messages ai_account_writing_preferences
    ai_room_writing_preferences ai_room_shared_writing_preferences
    ai_room_context_consents ai_personal_enablements ai_usage_reservations].freeze

  def initialize
    @db = ActiveRecord::Base.connection
    expected = "turbo_chat_sc1_drill_custom"
    unless Rails.env.test? && ENV["SC1_DRILL_DB"] == expected &&
        @db.select_value("SELECT current_database()") == expected &&
        ENV["RUNNER_TEMP"]&.start_with?("/")
      abort "SC1 drill refused: isolated CI database required."
    end
    @manifest = File.join(ENV.fetch("RUNNER_TEMP"), "#{expected}_baseline.json")
  end

  def run(stage)
    case stage
    when "seed" then seed!
    when "verify_up" then verify_up!
    when "verify_down" then verify_down!
    else abort "Usage: sc1_custom_preferences_migration_drill.rb seed|verify_up|verify_down"
    end
    puts "SC1 migration drill #{stage}: PASS"
  end

  private

  def ensure!(condition, detail)
    abort "SC1 migration drill FAIL: #{detail}" unless condition
  end

  def baseline
    BASELINE_TABLES.to_h do |table|
      quoted = @db.quote_table_name(table)
      rows = @db.select_values("SELECT row_to_json(snapshot)::text FROM (SELECT * FROM #{quoted} ORDER BY id) snapshot")
      [table, Digest::SHA256.hexdigest(JSON.generate(rows))]
    end
  end

  def ensure_baseline!
    ensure!(baseline == JSON.parse(File.read(@manifest)), "prior table contents changed")
  end

  def seed!
    ensure!(!@db.table_exists?(NEW_TABLE), "migration already applied")
    owner = User.create!(email: "sc1-owner@example.test", password: "synthetic-password-123")
    member = User.create!(email: "sc1-member@example.test", password: "synthetic-password-123")
    room = Room.create!(name: "SC1 synthetic drill", kind: "private_group", is_private: true, owner: owner)
    room.participants.create!(user: owner, group_role: "owner")
    room.participants.create!(user: member, group_role: "member")
    attrs = { profile_id: nil, writing_style: "technical_summary", language: "ru", tone: "warm" }
    AiRoomWritingPreference.create!(room: room, user: member, **attrs)
    AiAccountWritingPreference.create!(user: member, **attrs.merge(language: "es"))
    AiRoomSharedWritingPreference.create!(room: room, editor: owner, **attrs.merge(language: "en"))
    AiRoomContextConsent.find_or_initialize_by(room: room, user: member).grant!
    AiPersonalEnablement.create!(user: member, enabled: false)
    room.messages.create!(user: owner, body: "Synthetic message preserved by migration.")
    day = Date.new(2026, 12, 3)
    AiUsageReservation.create!(user: member, room: room, request_key_hash: "a" * 64,
      purpose: "beautify", state: "settled", reserved_ticks: 100, allocated_ticks: 10,
      actual_ticks: 10, day_utc: day, month_utc: day.beginning_of_month)
    File.write(@manifest, JSON.generate(baseline))
    File.chmod(0o600, @manifest)
  end

  def verify_up!
    ensure!(@db.table_exists?(NEW_TABLE), "new table absent")
    ensure_baseline!
    ensure!(@db.indexes(NEW_TABLE).any? { |index| index.unique && index.columns == %w[user_id room_id] },
      "unique member scope missing")
    keys = @db.foreign_keys(NEW_TABLE)
    %w[room user].each do |name|
      ensure!(keys.any? { |fk| fk.column == "#{name}_id" && fk.to_table == "#{name}s" && fk.on_delete == :cascade },
        "#{name} foreign key missing or incorrect")
    end
    ensure!(@db.select_value("SELECT count(*) FROM pg_constraint WHERE conname = 'custom_writing_preferences_nonnegative_lock'").to_i == 1,
      "nonnegative lock constraint missing")
    ensure!(AiRoomCustomWritingPreference.count.zero?, "unexpected historical backfill")
    room = Room.find_by!(name: "SC1 synthetic drill")
    member = User.find_by!(email: "sc1-member@example.test")
    service = AiWorkspace::RoomCustomWritingPreferences
    attrs = { profile_id: nil, writing_style: "friendly", language: "hy", tone: "warm" }
    first = service.write(room: room, actor: member, attributes: attrs, expected_revision: 0)
    ensure!(first[:revision] == 1 && first[:preference] == attrs, "initial snapshot mismatch")
    second = service.write(room: room, actor: member, attributes: attrs.merge(language: "en"), expected_revision: 1)
    ensure!(second[:revision] == 2, "revision did not advance")
    ensure_baseline!
  end

  def verify_down!
    ensure!(!@db.table_exists?(NEW_TABLE), "rollback did not remove new table")
    ensure_baseline!
  end
end

Sc1CustomPreferencesMigrationDrill.new.run(ARGV.fetch(0))
