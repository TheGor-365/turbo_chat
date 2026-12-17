# frozen_string_literal: true

require "json"
require "rbconfig"
require "time"

# Offline-only foreground control plane. The existing finite Rails entry point
# owns the journal, authorization, checkpoint and database preflight.
module DialogueProductPreviewSupervisor
  class InvalidConfiguration < StandardError; end

  class Configuration
    attr_reader :interval, :timeout, :grace, :max_failures, :stale_after

    def initialize(env, arguments)
      unless arguments.empty? && %w[test development].include?(env["RAILS_ENV"]) &&
          env["DIALOGUE_PRODUCT_PREVIEW_DB"] == "turbo_chat_product_preview" &&
          env["DIALOGUE_PRODUCT_PREVIEW_CONFIRM"] == "1" &&
          env["DIALOGUE_PRODUCT_SUPERVISOR_CONFIRM"] == "1" &&
          !env.key?("RAILWAY_PROJECT_ID") && !env.key?("RAILWAY_ENVIRONMENT_ID") &&
          self.class.valid_mount_path?(env["DIALOGUE_PRODUCT_PREVIEW_STATE_DIR"]) &&
          env["DIALOGUE_PRODUCT_PREVIEW_MOUNT"] == env["DIALOGUE_PRODUCT_PREVIEW_STATE_DIR"]
        raise InvalidConfiguration
      end

      @interval = integer!(env, "INTERVAL", 1..60)
      @timeout = integer!(env, "TIMEOUT", 1..120)
      @grace = integer!(env, "GRACE", 1..15)
      @max_failures = integer!(env, "MAX_FAILURES", 1..8)
      @stale_after = integer!(env, "STALE_AFTER", 2..300)
      raise InvalidConfiguration unless stale_after > interval + timeout

      freeze
    end

    def self.valid_mount_path?(path)
      path.is_a?(String) && path.match?(%r{\A/[a-zA-Z0-9_.-]+(?:/[a-zA-Z0-9_.-]+)*\z}) &&
        path.split("/").none? { |part| %w[. ..].include?(part) }
    end

    # Called in the Rails child ONLY after exact DB preflight. No fallback
    # directory, symlink or ancestor mount is accepted. This proves a mount
    # point in this namespace, not Railway volume identity or durability.
    def self.validate_mount!(directory, mountinfo: nil)
      raise InvalidConfiguration unless valid_mount_path?(directory) && File.realpath(directory) == directory

      info = mountinfo || File.read("/proc/self/mountinfo")
      raise InvalidConfiguration unless info.each_line.any? { |line| line.split(" ")[4] == directory }
      true
    rescue SystemCallError
      raise InvalidConfiguration
    end

    private

    def integer!(env, name, bounds)
      raw = env["DIALOGUE_PRODUCT_SUPERVISOR_#{name}"]
      raise InvalidConfiguration unless raw.is_a?(String) && raw.match?(/\A[1-9][0-9]{0,2}\z/)

      value = Integer(raw, 10)
      raise InvalidConfiguration unless bounds.cover?(value)
      value
    end
  end

  # Exactly one child at a time. Poll with monotonic time; wait/reap before
  # another tick. TERM/INT request a bounded graceful wait, then TERM/KILL.
  class Child
    def initialize(command:, clock:, sleeper:)
      @command = command
      @clock = clock
      @sleeper = sleeper
    end

    def call(timeout:, grace:, stopping:, heartbeat:)
      return :stopped if stopping.call

      pid = Process.spawn(*@command, pgroup: true, out: File::NULL, err: File::NULL)
      deadline = @clock.call + timeout
      stop_deadline = nil
      loop do
        result = Process.waitpid2(pid, Process::WNOHANG)
        if result
          pid = nil
          return :stopped if stopping.call
          return result.last.exitstatus || :failed
        end

        now = @clock.call
        if stopping.call
          stop_deadline ||= now + grace
          return :stopped if now >= stop_deadline
        elsif now >= deadline
          return :timeout
        end
        heartbeat.call
        @sleeper.call(0.1)
      end
    rescue SystemCallError
      :failed
    ensure
      if pid
        terminate(pid, "TERM")
        until_time = @clock.call + 1
        loop do
          if Process.waitpid2(pid, Process::WNOHANG)
            pid = nil
            break
          end
          break if @clock.call >= until_time
          @sleeper.call(0.1)
        end
        if pid
          terminate(pid, "KILL")
          Process.waitpid(pid)
        end
      end
    end

    private

    def terminate(pid, signal)
      Process.kill(signal, -pid)
    rescue Errno::ESRCH
      nil
    end
  end

  class Runner
    def initialize(config:, child:, clock:, sleeper:, emit:, wall_clock: -> { Time.now.utc })
      @config, @child, @clock, @sleeper, @emit, @wall_clock = config, child, clock, sleeper, emit, wall_clock
      @stopping = false
      @state = :initializing
      @failures = 0
      @last_success = nil
      @last_success_at = nil
      @last_emission = nil
    end

    # Safe to invoke from Ruby's signal trap: no IO, locks or child control.
    def request_stop
      @stopping = true
    end

    def run
      publish
      until @stopping
        outcome = @child.call(timeout: @config.timeout, grace: @config.grace,
          stopping: -> { @stopping }, heartbeat: -> { heartbeat })
        break if @stopping || outcome == :stopped

        case outcome
        when 0, 2
          @last_success = @clock.call
          @last_success_at = @wall_clock.call.iso8601
          @state = outcome == 0 ? :sweep_complete : :page_limit
          @failures = 0
        when 4
          @state = :configuration_blocked
          publish
          return 4
        else
          @state = outcome == 3 ? :busy : (outcome == :timeout ? :timeout : :failed)
          @failures += 1
        end
        publish
        if @failures >= @config.max_failures
          @state = :retry_exhausted
          publish
          return 1
        end

        delay = @failures.zero? ? @config.interval : [@config.interval * (2**@failures), 60].min
        wait(delay)
      end
      @state = :stopped
      publish
      0
    end

    def health
      age = @last_success && (@clock.call - @last_success).floor
      state = @stopping && @state != :stopped ? :stopping : @state
      fresh = age && (@clock.call - @last_success < @config.stale_after)
      state = :stale if %i[sweep_complete page_limit].include?(state) && !fresh
      { status: state, ready: !!(fresh && %i[sweep_complete page_limit].include?(state)),
        last_success_at: @last_success_at, seconds_since_success: age,
        consecutive_failures: @failures, paid_authorized: false, send_authorized: false }
    end

    private

    def wait(delay)
      deadline = @clock.call + delay
      until @stopping || @clock.call >= deadline
        heartbeat
        @sleeper.call([0.1, [deadline - @clock.call, 0.0].max].min)
      end
    end

    def heartbeat
      publish if @last_emission.nil? || @clock.call - @last_emission >= 1
    end

    def publish
      @last_emission = @clock.call
      @emit.call(health)
    end
  end
end
