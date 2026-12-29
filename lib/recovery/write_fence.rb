# frozen_string_literal: true

require "pg"

module Recovery
  # Cooperative PostgreSQL session lock for a DB + private-disk recovery unit.
  # The caller must supply a NEW, dedicated PG connection (not a pooled or
  # transaction-pooling connection) and use it for the database portion of work.
  # A writer holds a shared lock through its DB commit AND disk mutation;
  # a snapshot holds the exclusive lock through validation and capture.
  #
  # This primitive does not install application-wide write coverage. It cannot
  # undo partially committed disk/DB work or guarantee safety if its session
  # dies mid-operation; a snapshot must separately validate the complete pair.
  # No production callers are enabled by this slice.
  class WriteFence
    NAMESPACE = 0x5443_5246 # TC recovery fence; fixed across processes.
    RESOURCE = 1
    MAX_WAIT_MS = 30_000

    class Busy < StandardError; end
    class InvalidSession < StandardError; end

    def initialize(connect:)
      @connect = connect
    end

    def with_writer(timeout_ms: 5_000, &block)
      with_lock("pg_advisory_lock_shared", timeout_ms, &block)
    end

    def with_snapshot(timeout_ms: 5_000, &block)
      with_lock("pg_advisory_lock", timeout_ms, &block)
    end

    private

    def with_lock(function, timeout_ms)
      unless timeout_ms.is_a?(Integer) && (1..MAX_WAIT_MS).cover?(timeout_ms)
        raise ArgumentError, "invalid recovery lock wait"
      end
      raise ArgumentError, "recovery lock requires a block" unless block_given?

      connection = @connect.call
      unless connection.transaction_status == PG::PQTRANS_IDLE
        raise InvalidSession, "recovery lock session must start idle"
      end
      backend_pid = connection.backend_pid
      connection.exec_params("SELECT set_config('lock_timeout', $1, false)", ["#{timeout_ms}ms"])
      connection.exec_params("SELECT set_config('statement_timeout', $1, false)", ["#{timeout_ms + 1_000}ms"])
      begin
        connection.exec("SELECT #{function}(#{NAMESPACE}, #{RESOURCE})")
      rescue PG::LockNotAvailable, PG::QueryCanceled
        raise Busy, "recovery lock acquisition timed out"
      end
      connection.exec("RESET lock_timeout")
      connection.exec("RESET statement_timeout")

      result = yield connection
      # Never report success after an abandoned transaction or a reconnect.
      # This check does not replace independent consistency validation.
      unless connection.transaction_status == PG::PQTRANS_IDLE &&
          connection.exec("SELECT pg_backend_pid()").getvalue(0, 0).to_i == backend_pid
        raise InvalidSession, "recovery lock session changed or has unfinished work"
      end
      result
    ensure
      # Session closure releases both shared and exclusive locks even after
      # exceptions; never hand a session with a held advisory lock to a pool.
      connection.finish if connection && !connection.finished?
    end
  end
end
