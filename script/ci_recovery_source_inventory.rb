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

ActiveRecord::Base.connection_pool.with_connection do |adapter|
  abort "Refusing non-disposable or writable inventory database" unless
    adapter.select_value("SELECT current_database()") == "turbo_chat_pro" &&
    adapter.select_value("SHOW transaction_read_only") == "on" &&
    adapter.raw_connection.server_version / 10_000 == 18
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
  receipt = Recovery::InventoryReceipt.capture
  abort "Refusing empty synthetic source inventory" unless
    receipt["blob_count"] >= 4 && receipt["attachment_count"] >= 3 &&
    receipt["total_bytes"].positive?
  puts "RECOVERY_INVENTORY=#{JSON.generate(receipt)}"
rescue Recovery::BlobInventory::InvalidPair => error
  abort "Refusing source inventory: #{error.message}"
end
