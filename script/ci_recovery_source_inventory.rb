# frozen_string_literal: true

# Rails runner for the existing disposable production-image recovery smoke.
# The runtime boot mount is an empty tmpfs; actual fixture media is mounted
# read-only at a separate path. Never change the production storage guard.
require "json"
require Rails.root.join("lib/recovery/inventory_receipt")

expected_db = ENV.fetch("RELAY_CI_SOURCE_DB", "")
abort "Refusing inventory outside isolated CI source" unless Rails.env.production? &&
  ENV["RELAY_CI_READ_ONLY_INVENTORY"] == "1" &&
  expected_db.match?(/\Arelay-smoke-[0-9]+-[0-9]+-postgres\z/) &&
  ENV["PGHOST"] == expected_db &&
  ENV["TURBO_CHAT_STORAGE_ROOT"] == "/data/ci-inventory-boot" &&
  ENV["RAILWAY_VOLUME_MOUNT_PATH"] == "/data/ci-inventory-boot" &&
  ENV["RAILWAY_VOLUME_NAME"] == "ci-only-inventory-boot"

# The inventory connection itself is the sole permitted source DB backend.
# Use a separate fresh statement before and after capture, not cached stats.
def assert_source_quiescence!(adapter)
  probe = Rails.root.join("script/ci_recovery_quiescence.sql").read
  counts = adapter.raw_connection.exec(probe).values.map { |row| row.map(&:to_s) }
  abort "Refusing source inventory: PostgreSQL quiescence not proven" unless counts == [%w[1 0 0]]
end

ActiveRecord::Base.connection_pool.with_connection do |adapter|
  assert_source_quiescence!(adapter)
end

root = "/data/ci-recovery-source"
abort "Refusing inventory without read-only synthetic source mount" unless
  File.directory?(root) && !File.writable?(root) &&
  ActiveStorage::Blob.service.is_a?(ActiveStorage::Service::DiskService) &&
  ActiveStorage::Blob.service.name.to_s == "private_persistent_disk"

# Every persisted original must resolve through the actual read-only source
# disk service. No fallback to the empty writable boot mount.
registry = ActiveStorage::Service::Registry.new(
  "private_persistent_disk" => { "service" => "Disk", "root" => root }
)
ActiveStorage::Blob.services = registry
ActiveStorage::Blob.service = registry.fetch("private_persistent_disk")
abort "Refusing unexpected blob service" if
  ActiveStorage::Blob.where.not(service_name: "private_persistent_disk").exists?

begin
  ActiveRecord::Base.connection_pool.with_connection do |adapter|
    assert_source_quiescence!(adapter)
    receipt = Recovery::InventoryReceipt.capture
    assert_source_quiescence!(adapter)
    abort "Refusing empty synthetic source inventory" unless
      receipt["blob_count"] >= 4 && receipt["attachment_count"] >= 3 &&
      receipt["total_bytes"].positive?
    puts "RECOVERY_INVENTORY=#{JSON.generate(receipt)}"
  end
rescue Recovery::BlobInventory::InvalidPair => error
  abort "Refusing source inventory: #{error.message}"
end
