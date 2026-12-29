# frozen_string_literal: true

require "pg"

module Recovery
  # Cooperative PostgreSQL session lock for a DB + private-disk recovery unit.
  # Dedicated writers/snapshots use a NEW PG connection; Rails writers may
  # borrow their already leased session through with_leased_writer. Never use
  # transaction-pooling connections; DB work must use the locked session.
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

    def initialize(connect: nil)
      @connect = connect
    end

    def with_writer(timeout_ms: 5_000, &block)
      with_lock("pg_advisory_lock_shared", timeout_ms, &block)
    end

    def with_snapshot(timeout_ms: 5_000, &block)
      with_lock("pg_advisory_lock", timeout_ms, &block)
    end

    # Borrow an already leased, idle PostgreSQL session from a Rails adapter.
    # The caller must discard it if cleanup cannot prove the session is clean.
    # Do not enter from an open transaction; the lock must cover after_commit.
    def with_leased_writer(connection:, discard:, timeout_ms: 5_000)
      validate_wait!(timeout_ms)
      raise ArgumentError, "recovery lock requires a block" unless block_given?
      raise ArgumentError, "discard callback required" unless discard.respond_to?(:call)
      unless connection.transaction_status == PG::PQTRANS_IDLE
        raise InvalidSession, "recovery writer must start outside a transaction"
      end

      backend_pid = connection.backend_pid
      raise InvalidSession, "nested recovery lock on leased session" if holds_recovery_lock?(connection)
      settings = connection.exec("SELECT current_setting('lock_timeout'), current_setting('statement_timeout')").values.fetch(0)
      acquired = false
      begin
        acquire(connection, "pg_advisory_lock_shared", timeout_ms)
        acquired = true
        restore_settings(connection, settings)
        result = yield connection
        verify_session!(connection, backend_pid)
        result
      ensure
        begin
          verify_session!(connection, backend_pid)
          if acquired
            unlocked = connection.exec("SELECT pg_advisory_unlock_shared(#{NAMESPACE}, #{RESOURCE})").getvalue(0, 0)
            raise InvalidSession, "recovery writer lock not held" unless unlocked == "t" || unlocked == true
          end
          raise InvalidSession, "recovery lock still held" if holds_recovery_lock?(connection)
          restore_settings(connection, settings)
        rescue StandardError
          # Never return a potentially locked or broken session to the pool.
          discard.call
          raise InvalidSession, "recovery writer session cleanup failed"
        end
      end
    end

    private

    def validate_wait!(timeout_ms)
      unless timeout_ms.is_a?(Integer) && (1..MAX_WAIT_MS).cover?(timeout_ms)
        raise ArgumentError, "invalid recovery lock wait"
      end
    end

    def acquire(connection, function, timeout_ms)
      connection.exec_params("SELECT set_config('lock_timeout', $1, false)", ["#{timeout_ms}ms"])
      connection.exec_params("SELECT set_config('statement_timeout', $1, false)", ["#{timeout_ms + 1_000}ms"])
      begin
        connection.exec("SELECT #{function}(#{NAMESPACE}, #{RESOURCE})")
      rescue PG::LockNotAvailable, PG::QueryCanceled
        raise Busy, "recovery lock acquisition timed out"
      end
    end

    def restore_settings(connection, settings)
      connection.exec_params("SELECT set_config('lock_timeout', $1, false), set_config('statement_timeout', $2, false)", settings)
    end

    def holds_recovery_lock?(connection)
      value = connection.exec(<<~SQL).getvalue(0, 0)
        SELECT EXISTS (
          SELECT 1 FROM pg_locks WHERE locktype = 'advisory'
          AND pid = pg_backend_pid() AND classid = #{NAMESPACE}
          AND objid = #{RESOURCE} AND objsubid = 2 AND granted
        )
      SQL
      value == "t" || value == true
    end

    def verify_session!(connection, backend_pid)
      unless connection.transaction_status == PG::PQTRANS_IDLE &&
          connection.exec("SELECT pg_backend_pid()").getvalue(0, 0).to_i == backend_pid
        raise InvalidSession, "recovery lock session changed or has unfinished work"
      end
    end

    def with_lock(function, timeout_ms)
      validate_wait!(timeout_ms)
      raise ArgumentError, "recovery lock requires a block" unless block_given?
      raise ArgumentError, "dedicated connection factory required" unless @connect.respond_to?(:call)

      connection = @connect.call
      unless connection.transaction_status == PG::PQTRANS_IDLE
        raise InvalidSession, "recovery lock session must start idle"
      end
      backend_pid = connection.backend_pid
      acquire(connection, function, timeout_ms)
      connection.exec("RESET lock_timeout")
      connection.exec("RESET statement_timeout")

      result = yield connection
      # Never report success after an abandoned transaction or a reconnect.
      # This check does not replace independent consistency validation.
      verify_session!(connection, backend_pid)
      result
    ensure
      # Session closure releases both shared and exclusive locks even after
      # exceptions; never hand a session with a held advisory lock to a pool.
      connection.finish if connection && !connection.finished?
    end
  end
end
