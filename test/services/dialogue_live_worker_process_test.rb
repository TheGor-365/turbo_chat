# frozen_string_literal: true

require "test_helper"
require_relative "../../script/lib/dialogue_live_worker_process"

class DialogueLiveWorkerProcessTest < ActiveSupport::TestCase
  ProcessRunner = DialogueLiveWorkerProcess

  def enabled_env(overrides = {})
    {
      "RAILS_ENV" => "production",
      "DIALOGUE_LIVE_PILOT_WORKER" => "1",
      "DIALOGUE_LIVE_PILOT_INTENT" => "1",
      "DIALOGUE_LIVE_PILOT_DISPATCH" => "1",
      "DIALOGUE_LIVE_PILOT_WORKER_INTERVAL" => "5"
    }.merge(overrides)
  end

  test "configuration is production-only, explicitly gated and interval bounded" do
    config = ProcessRunner::Configuration.new(enabled_env)
    assert_equal 5, config.interval

    [
      {"RAILS_ENV" => "test"},
      {"DIALOGUE_LIVE_PILOT_WORKER" => "0"},
      {"DIALOGUE_LIVE_PILOT_INTENT" => "0"},
      {"DIALOGUE_LIVE_PILOT_DISPATCH" => "0"},
      {"DIALOGUE_LIVE_PILOT_WORKER_INTERVAL" => "0"},
      {"DIALOGUE_LIVE_PILOT_WORKER_INTERVAL" => "61"},
      {"DIALOGUE_LIVE_PILOT_WORKER_INTERVAL" => "1.5"},
      {"DIALOGUE_LIVE_PILOT_WORKER_INTERVAL" => " 5"}
    ].each do |override|
      assert_raises(ProcessRunner::InvalidConfiguration) do
        ProcessRunner::Configuration.new(enabled_env(override))
      end
    end
  end

  test "one canonical tick per interval and graceful stop never grants authority" do
    calls = 0
    emitted = []
    runner = nil
    runner = ProcessRunner::Runner.new(
      config: ProcessRunner::Configuration.new(enabled_env),
      tick: -> { calls += 1; {status: :admission_blocked} },
      emit: ->(payload) { emitted << payload },
      sleeper: ->(_seconds) { runner.request_stop }
    )

    assert_equal 0, runner.run
    assert_equal 1, calls
    assert_equal %w[started tick stopped], emitted.map { |row| row[:status] }
    assert_equal "admission_blocked", emitted[1][:outcome]
    assert emitted.all? { |row| row[:paid_authorized] == false && row[:send_authorized] == false &&
      row[:retry_authorized] == false && row[:settlement_authorized] == false }
  end

  test "unexpected tick failure stops the process without another tick" do
    calls = 0
    emitted = []
    runner = ProcessRunner::Runner.new(
      config: ProcessRunner::Configuration.new(enabled_env),
      tick: -> { calls += 1; raise IOError, "private payload must not be logged" },
      emit: ->(payload) { emitted << payload },
      sleeper: ->(_seconds) { flunk "must not sleep or retry after an unexpected failure" }
    )

    assert_equal 1, runner.run
    assert_equal 1, calls
    assert_equal "fatal", emitted.last[:status]
    assert_equal "IOError", emitted.last[:error_class]
    refute emitted.any? { |row| row.to_s.include?("private payload") }
    assert emitted.all? { |row| row[:paid_authorized] == false && row[:send_authorized] == false }
  end

  test "signal request before the next tick stops cleanly" do
    calls = 0
    emitted = []
    runner = nil
    runner = ProcessRunner::Runner.new(
      config: ProcessRunner::Configuration.new(enabled_env),
      tick: -> { calls += 1; runner.request_stop; {status: :blocked} },
      emit: ->(payload) { emitted << payload },
      sleeper: ->(_seconds) { flunk "stopped process must not wait" }
    )

    assert_equal 0, runner.run
    assert_equal 1, calls
    assert_equal "stopped", emitted.last[:status]
  end
end
