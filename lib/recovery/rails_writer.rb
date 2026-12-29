# frozen_string_literal: true

require_relative "write_fence"

module Recovery
  # Explicit operation boundary, not an HTTP middleware or automatic job hook.
  # The current Rails thread leases the same primary PostgreSQL session for
  # advisory locking and Active Record work, including after_commit uploads.
  # Call only at the outer boundary, before any DB write/transaction.
  class RailsWriter
    def initialize(pool: ActiveRecord::Base.connection_pool)
      @pool = pool
    end

    def call(timeout_ms: 5_000)
      raise ArgumentError, "recovery writer requires a block" unless block_given?

      @pool.with_connection do |adapter|
        unless adapter.adapter_name == "PostgreSQL" && !adapter.transaction_open?
          raise WriteFence::InvalidSession, "recovery writer requires an idle PostgreSQL adapter"
        end

        raw = adapter.raw_connection
        WriteFence.new.with_leased_writer(connection: raw,
          discard: -> { adapter.disconnect! }, timeout_ms: timeout_ms) do
          result = yield
          unless adapter.raw_connection.equal?(raw)
            adapter.disconnect!
            raise WriteFence::InvalidSession, "Rails replaced the locked session"
          end
          result
        end
      end
    end
  end
end
