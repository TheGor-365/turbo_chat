# frozen_string_literal: true

# Isolated CI only. Never use an owner database.
require "digest"
require "json"
require_relative "../config/environment"

db = ActiveRecord::Base.connection
expected = "turbo_chat_s5_drill_knowledge"
abort "Isolated S5 CI database required" unless Rails.env.test? &&
  ENV["S5_DRILL_DB"] == expected &&
  db.select_value("SELECT current_database()") == expected &&
  ENV["RUNNER_TEMP"]&.start_with?("/")
manifest = File.join(ENV.fetch("RUNNER_TEMP"), "#{expected}_baseline.json")
tables = %w[users rooms participants messages ai_room_context_consents ai_personal_enablements
  ai_usage_reservations ai_room_custom_writing_preferences]
baseline = -> do
  tables.to_h do |table|
    quoted = db.quote_table_name(table)
    rows = db.select_values("SELECT row_to_json(snapshot)::text FROM (SELECT * FROM #{quoted} ORDER BY id) snapshot")
    [table, Digest::SHA256.hexdigest(JSON.generate(rows))]
  end
end
check = ->(condition, detail) { abort("S5 drill FAIL: #{detail}") unless condition }
case ARGV.fetch(0)
when "seed"
  check.call(!db.table_exists?("ai_knowledge_assets"), "already migrated")
  owner = User.create!(email: "s5-owner@example.test", password: "synthetic-password-123")
  member = User.create!(email: "s5-member@example.test", password: "synthetic-password-123")
  room = Room.create_private_room([owner, member], "private_#{[owner.id, member.id].sort.join('_')}")
  room.messages.create!(user: owner, body: "Catalogue scope remains unapproved.")
  AiRoomContextConsent.find_or_initialize_by(room: room, user: owner).grant!
  File.write(manifest, JSON.generate(baseline.call))
  File.chmod(0o600, manifest)
when "verify_up"
  check.call(db.table_exists?("ai_knowledge_assets"), "missing table")
  check.call(baseline.call == JSON.parse(File.read(manifest)), "prior data changed")
  check.call(AiKnowledgeAsset.count.zero?, "unexpected historical backfill")
  owner = User.find_by!(email: "s5-owner@example.test")
  room = Room.find_by!(name: "private_#{User.where(email: ["s5-owner@example.test", "s5-member@example.test"]).order(:id).pluck(:id).join('_')}")
  service = AiWorkspace::KnowledgeAssets.new
  asset = service.create!(room: room, actor: owner, text: "Catalogue price must be confirmed before quoting.")
  asset = service.share!(room: room, actor: owner, id: asset.id,
    expected_revision: asset.lock_version, confirmed: true)
  check.call(asset.shared_membership_id.present?, "explicit share not stored")
  check.call(baseline.call == JSON.parse(File.read(manifest)), "old data changed after write")
when "verify_down"
  check.call(!db.table_exists?("ai_knowledge_assets"), "rollback failed")
  check.call(baseline.call == JSON.parse(File.read(manifest)), "prior data changed on rollback")
else
  abort "Unknown stage"
end
puts "S5 isolated knowledge migration #{ARGV.fetch(0)}: PASS"
