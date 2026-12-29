# frozen_string_literal: true

require_relative "blob_inventory"

module Recovery
  # A small versioned receipt for the validated original/attachment inventory.
  # It contains no names, individual keys, message bodies or actual file bytes.
  # Store it INSIDE the protected backup unit, never as a substitute for its
  # DB/archive integrity or a verified write-quiescent window.
  class InventoryReceipt
    class Mismatch < StandardError; end
    FIELDS = %w[schema blob_count attachment_count total_bytes fingerprint].freeze

    def self.capture
      result = BlobInventory.new.call
      {
        "schema" => 1,
        "blob_count" => result.blob_count,
        "attachment_count" => result.attachment_count,
        "total_bytes" => result.total_bytes,
        "fingerprint" => result.fingerprint
      }.freeze
    end

    def self.verify!(expected, actual: capture)
      unless valid?(expected) && valid?(actual) && expected == actual
        raise Mismatch, "recovery original/attachment inventory differs from source receipt"
      end
      true
    end

    def self.valid?(value)
      value.is_a?(Hash) && value.keys.all? { |key| key.is_a?(String) } && value.keys.sort == FIELDS.sort &&
        value["schema"] == 1 &&
        %w[blob_count attachment_count total_bytes].all? { |key|
          value[key].is_a?(Integer) && value[key] >= 0
        } &&
        value["fingerprint"].is_a?(String) && value["fingerprint"].match?(/\A[0-9a-f]{64}\z/)
    end
    private_class_method :valid?
  end
end
