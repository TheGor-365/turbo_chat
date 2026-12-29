# frozen_string_literal: true

# Same disposable PG18 job/database as recovery_fence_drill.rb, after migrations.
# The real Rails models, callbacks, Active Storage disk service and framework
# purge job run here. Pause hooks are restricted to THIS CI process.
require "base64"
require "stringio"
require "timeout"
require "thread"

unless ENV["GITHUB_ACTIONS"] == "true" &&
    ENV["RAILS_ENV"] == "test" &&
    ENV["RECOVERY_FENCE_DRILL_DB"] == "turbo_chat_recovery_fence_ci" &&
    ENV["DATABASE_URL"] == "postgresql://postgres:postgres@127.0.0.1:5432/turbo_chat_recovery_fence_ci"
  abort "Refusing non-disposable Rails recovery drill"
end

require_relative "../config/environment"
require_relative "../lib/recovery/rails_writer"
require_relative "../lib/recovery/blob_inventory"

def check(condition, label)
  raise "FAIL: #{label}" unless condition
end

def connect
  PG.connect(host: "127.0.0.1", port: 5432, user: "postgres", password: "postgres",
    dbname: "turbo_chat_recovery_fence_ci", connect_timeout: 5)
end

def fence
  Recovery::WriteFence.new(connect: method(:connect))
end

def writer(&block)
  Recovery::RailsWriter.new.call(&block)
end

def inventory
  fence.with_snapshot { Recovery::BlobInventory.new.call }
end

def expect_busy(label)
  yield
  raise "FAIL: #{label}: lock granted"
rescue Recovery::WriteFence::Busy
  puts "PASS: #{label}"
end

def expect_incomplete(label)
  inventory
  raise "FAIL: #{label}: inconsistent snapshot accepted"
rescue Recovery::BlobInventory::InvalidPair
  puts "PASS: #{label}"
end

# Use a real DiskService method, pausing immediately before I/O so the
# controlling independent DB session can inspect the actual committed state.
module RecoveryRailsDrillPause
  def upload(key, *args, **kwargs)
    recovery_drill_pause(:upload, key)
    super
  end

  def delete(key)
    recovery_drill_pause(:delete, key)
    super
  end

  private

  def recovery_drill_pause(operation, key)
    gate = Thread.current[:recovery_drill_gate]
    return unless gate && gate[:operation] == operation

    Thread.current[:recovery_drill_gate] = nil
    pid = ActiveRecord::Base.connection_pool.with_connection do |adapter|
      adapter.raw_connection.backend_pid
    end
    gate[:ready] << [key, pid]
    gate[:release].pop
  end
end

def pause_during(operation, work, &inspect)
  gate = { operation: operation, ready: Queue.new, release: Queue.new }
  thread = Thread.new do
    Thread.current[:recovery_drill_gate] = gate
    writer { work.call }
  end
  key, pid = Timeout.timeout(20) { gate[:ready].pop }
  inspect.call(key, pid)
  gate[:release] << true
  Timeout.timeout(20) { thread.value }
ensure
  if thread&.alive?
    gate[:release] << true
    thread.join(10)
  end
end

def assert_writer_lock(pid)
  connection = connect
  result = connection.exec_params(<<~SQL, [pid]).getvalue(0, 0)
    SELECT EXISTS (SELECT 1 FROM pg_locks WHERE locktype = 'advisory'
      AND pid = $1 AND classid = #{Recovery::WriteFence::NAMESPACE}
      AND objid = #{Recovery::WriteFence::RESOURCE} AND objsubid = 2
      AND mode = 'ShareLock' AND granted)
  SQL
  check(result == "t", "actual Rails connection holds shared recovery lock")
ensure
  connection&.finish
end

def attachment(bytes, filename, content_type)
  { io: StringIO.new(bytes), filename: filename, content_type: content_type }
end

check(Rails.env.test?, "test-only Rails boot")
ActiveRecord::Base.connection_pool.with_connection do |adapter|
  check(adapter.select_value("SELECT current_database()") == "turbo_chat_recovery_fence_ci",
    "disposable Rails DB identity")
  check(adapter.raw_connection.server_version / 10_000 == 18, "Rails PostgreSQL18")
end
service = ActiveStorage::Blob.service
check(service.is_a?(ActiveStorage::Service::DiskService) && service.name.to_s == "test",
  "isolated test disk service")
check(File.expand_path(service.root) == Rails.root.join("tmp/storage").to_s, "test disk root")
check(ActiveStorage::Blob.count.zero? && ActiveStorage::Attachment.count.zero?,
  "fresh disposable Rails storage")
ActiveStorage::Service::DiskService.prepend(RecoveryRailsDrillPause)
ActiveJob::Base.queue_adapter = :test

owner, member, outsider, room = writer do
  accounts = %w[owner member outsider].map do |role|
    User.create!(email: "recovery-#{role}@example.test", password: "synthetic-password-123")
  end
  dm = Room.create_private_room(accounts.first(2), "private_#{accounts.first(2).map(&:id).sort.join('_')}")
  [*accounts, dm]
end
check(room.accessible_to?(owner) && room.accessible_to?(member) && !room.accessible_to?(outsider),
  "actual private room membership")
bytes = "synthetic private message attachment\n"
message = pause_during(:upload, -> {
  Message.create!(room: Room.find(room.id), user: User.find(owner.id), body: "recovery fixture",
    origin: "manual", attachments: [attachment(bytes, "recovery.txt", "text/plain")])
}) do |key, pid|
  assert_writer_lock(pid)
  check(ActiveStorage::Blob.exists?(key: key), "real blob DB commit precedes disk upload")
  check(!service.exist?(key), "real upload has not yet written disk bytes")
  expect_busy("snapshot refused while real Rails after_commit upload is pending") do
    fence.with_snapshot(timeout_ms: 150) { raise "snapshot unexpectedly entered" }
  end
end
blob = message.reload.attachments.first.blob
check(blob.download == bytes, "real message attachment persisted")
first = inventory
check(first.blob_count == 1 && first.attachment_count == 1 && first.total_bytes == bytes.bytesize,
  "full initial blob inventory")
check(inventory.fingerprint == first.fingerprint, "stable inventory fingerprint")

# Rejection must still rely on the canonical room validation, not the fence.
writer do
  denied = Message.new(room: room, user: outsider, body: "denied", origin: "manual",
    attachments: [attachment("not authorized", "denied.txt", "text/plain")])
  check(!denied.save && denied.errors[:room].any?, "unrelated account denied by room validation")
end
check(inventory.fingerprint == first.fingerprint, "denied write did not change storage inventory")

# A direct upload row with no file is impossible through public routes here;
# create the incomplete real blob row only as a disposable recovery fixture.
incomplete = writer do
  ActiveStorage::Blob.create_before_direct_upload!(filename: "incomplete.txt", byte_size: bytes.bytesize,
    checksum: Base64.strict_encode64(Digest::MD5.digest(bytes)), content_type: "text/plain")
end
expect_incomplete("inventory rejected real missing Active Storage original")
writer { service.upload(incomplete.key, StringIO.new(bytes), checksum: incomplete.checksum) }
check(inventory.blob_count == 2, "unattached blob also verified")
writer { service.upload(incomplete.key, StringIO.new("x" * bytes.bytesize)) }
expect_incomplete("inventory rejected same-size corrupted original")
writer { service.upload(incomplete.key, StringIO.new(bytes), checksum: incomplete.checksum) }
check(inventory.blob_count == 2, "fixture reconciliation verified")

# Exercise the real attachment detach/enqueue and framework PurgeJob separately.
writer { message.reload.attachments.first.purge_later }
check(ActiveStorage::Blob.exists?(blob.id) && service.exist?(blob.key), "deferred purge kept original until job")
check(ActiveJob::Base.queue_adapter.enqueued_jobs.any? { |job| job[:job] == ActiveStorage::PurgeJob },
  "actual Active Storage purge job enqueued")
pause_during(:delete, -> { ActiveStorage::PurgeJob.perform_now(ActiveStorage::Blob.find(blob.id)) }) do |key, pid|
  assert_writer_lock(pid)
  check(!ActiveStorage::Blob.exists?(blob.id) && service.exist?(key), "purge DB commit precedes disk deletion")
  expect_busy("snapshot refused while real framework purge deletes disk bytes") do
    fence.with_snapshot(timeout_ms: 150) { raise "snapshot unexpectedly entered" }
  end
end
check(!service.exist?(blob.key) && inventory.blob_count == 1 && inventory.attachment_count.zero?,
  "real purge completed")
writer { message.reload.destroy! }
check(!Message.exists?(message.id), "real message destroy")

png = Base64.strict_decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+j5h8AAAAASUVORK5CYII=")
writer { owner.reload.avatar.attach(attachment(png, "avatar.png", "image/png")) }
old_avatar = owner.reload.avatar.blob
check(inventory.attachment_count == 1, "real avatar upload")
writer { owner.reload.avatar.attach(attachment(png, "replacement.png", "image/png")) }
check(owner.reload.avatar.blob.id != old_avatar.id, "real avatar replacement")
check(ActiveStorage::Blob.exists?(old_avatar.id), "previous avatar awaiting purge")
writer { ActiveStorage::PurgeJob.perform_now(ActiveStorage::Blob.find(old_avatar.id)) }
check(!service.exist?(old_avatar.key) && inventory.attachment_count == 1, "old avatar purged")

# Lease cleanup: a refused writer, an exception and an open transaction
# must not leak an advisory lock or change the adapter's session timeouts.
ActiveRecord::Base.connection_pool.with_connection do |adapter|
  original = adapter.raw_connection.exec("SELECT current_setting('lock_timeout'), current_setting('statement_timeout')").values.first
  fence.with_snapshot do
    expect_busy("exclusive snapshot rejects real Rails writer before entry") do
      Recovery::RailsWriter.new.call(timeout_ms: 150) { raise "writer unexpectedly entered" }
    end
  end
  begin
    writer { raise "intentional writer exception" }
  rescue RuntimeError => error
    raise unless error.message == "intentional writer exception"
  end
  adapter.transaction do
    begin
      writer { raise "open transaction accepted" }
    rescue Recovery::WriteFence::InvalidSession
      # Correct: cannot start inside an open transaction.
    end
  end
  after = adapter.raw_connection.exec("SELECT current_setting('lock_timeout'), current_setting('statement_timeout')").values.first
  check(original == after, "borrowed session settings restored")
end
final = inventory
check(final.blob_count == 2 && final.attachment_count == 1, "final complete inventory")
puts "PASS: real Rails upload, authorization, Active Storage purge job, avatar replacement, complete blob inventory and leased session cleanup"
