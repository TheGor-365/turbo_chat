# frozen_string_literal: true

require "json"

# Foreground production process for the canonical live Dialogue worker.
# This is deliberately separate from the disposable offline preview supervisor.
module DialogueLiveWorkerProcess
  class InvalidConfiguration < StandardError; end
  class InvalidOutcome < StandardError; end

  class Configuration
    attr_reader :interval

    def initialize(env)
      unless env["RAILS_ENV"] == "production" &&
          env["DIALOGUE_LIVE_PILOT_WORKER"] == "1" &&
          env["DIALOGUE_LIVE_PILOT_INTENT"] == "1" &&
          env["DIALOGUE_LIVE_PILOT_DISPATCH"] == "1"
        raise InvalidConfiguration, "live worker is not explicitly enabled"
      end

      raw = env.fetch("DIALOGUE_LIVE_PILOT_WORKER_INTERVAL", "5")
      raise InvalidConfiguration unless raw.match?(/\\A[1-9][0-9]?\\z/)
      @interval = Integer(raw, 10)
      raise InvalidConfiguration unless (1..60).cover?(@interval)
      freeze
    end
  end

  class Runner
    def initialize(config:, tick:, emit:, sleeper: ->(seconds) { sleep(seconds) })
      @config, @tick, @emit, @sleeper = config, tick, emit, sleeper
      @stopping = false
      @sequence = 0
    end

    # Signal traps call only this in-memory flag setter.
    def request_stop
      @stopping = true
    end

    def run
      emit(status: "started")
      until @stopping
        begin
          result = @tick.call
          raise InvalidOutcome unless result.is_a?(Hash) &&
            result[:status].to_s.match?(/\\A[a-z_]{1,48}\\z/)

          @sequence += 1
          emit(status: "tick", outcome: result[:status].to_s, sequence: @sequence)
        rescue StandardError => error
          # An unexpected failure ends this process. Never loop blindly over
          # a possibly committed transport intent; durable state is inspected
          # by the next explicitly supervised process start.
          emit(status: "fatal", error_class: error.class.name.to_s[0, 96])
          return 1
        end

        break if @stopping
        @sleeper.call(@config.interval)
      end

      emit(status: "stopped", sequence: @sequence)
      0
    end

    private

    def emit(payload)
      @emit.call(payload.merge(paid_authorized: false, send_authorized: false,
        retry_authorized: false, settlement_authorized: false))
    end
  end
end
