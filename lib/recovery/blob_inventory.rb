# frozen_string_literal: true

require "base64"
require "digest"
require "json"

module Recovery
  # Read-only inventory of ALL persisted Active Storage blob originals,
  # including unreferenced blobs and tracked derivatives. Call under an
  # exclusive recovery fence after all cooperating writers have drained.
  # This is not an orphan-file deletion tool or a whole-database checksum.
  class BlobInventory
    class InvalidPair < StandardError; end
    Result = Struct.new(:blob_count, :attachment_count, :total_bytes, :fingerprint, keyword_init: true)

    def call
      manifest = Digest::SHA256.new
      total_bytes = 0
      blob_count = 0
      attachment_count = 0

      ActiveStorage::Blob.find_each do |blob|
        unless blob.service.is_a?(ActiveStorage::Service::DiskService) &&
            blob.checksum.present? && blob.byte_size.is_a?(Integer) && blob.byte_size >= 0
          raise InvalidPair, "unsupported or incomplete blob metadata"
        end

        md5 = Digest::MD5.new
        sha256 = Digest::SHA256.new
        bytes = 0
        blob.service.download(blob.key) do |chunk|
          bytes += chunk.bytesize
          # Limit reading if actual content exceeds persisted metadata.
          raise InvalidPair, "blob byte size mismatch" if bytes > blob.byte_size
          md5.update(chunk)
          sha256.update(chunk)
        end

        unless bytes == blob.byte_size && Base64.strict_encode64(md5.digest) == blob.checksum
          raise InvalidPair, "blob content or byte size mismatch"
        end
        manifest.update(JSON.generate(["blob", blob.id, blob.key, blob.service_name,
          bytes, sha256.hexdigest]) + "\n")
        total_bytes += bytes
        blob_count += 1
      end

      if ActiveStorage::Attachment.where.not(blob_id: ActiveStorage::Blob.select(:id)).exists?
        raise InvalidPair, "attachment references a missing blob"
      end
      ActiveStorage::Attachment.find_each do |attachment|
        manifest.update(JSON.generate(["attachment", attachment.id, attachment.record_type,
          attachment.record_id, attachment.name, attachment.blob_id]) + "\n")
        attachment_count += 1
      end

      unless ActiveStorage::Blob.count == blob_count && ActiveStorage::Attachment.count == attachment_count
        raise InvalidPair, "blob or attachment inventory changed"
      end
      Result.new(blob_count: blob_count, attachment_count: attachment_count,
        total_bytes: total_bytes, fingerprint: manifest.hexdigest).freeze
    rescue ActiveStorage::FileNotFoundError, SystemCallError, IOError
      # Do not include filenames, keys, or private content in failure output.
      raise InvalidPair, "blob original missing or unreadable"
    end
  end
end
