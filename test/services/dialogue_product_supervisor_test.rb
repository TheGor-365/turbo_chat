# frozen_string_literal: true

require "test_helper"
require_relative "../../script/lib/dialogue_product_supervisor"
require "tmpdir"

class DialogueProductSupervisorTest < Minitest::Test
  Supervisor = DialogueProductPreviewSupervisor

  def configuration(overrides = {}, arguments = [])
    env = {
      "RAILS_ENV" => "test",
      "DIALOGUE_PRODUCT_PREVIEW_DB" => "turbo_chat_product_preview",
      "DIALOGUE_PRODUCT_PREVIEW_CONFIRM" => "1",
      "DIALOGUE_PRODUCT_SUPERVISOR_CONFIRM" => "1",
      "DIALOGUE_PRODUCT_PREVIEW_STATE_DIR" => "/isolated/preview",
      "DIALOGUE_PRODUCT_PREVIEW_MOUNT" => "/isolated/preview",
      "DIALOGUE_PRODUCT_SUPERVISOR_INTERVAL" => "1",
      "DIALOGUE_PRODUCT_SUPERVISOR_TIMEOUT" => "2",
      "DIALOGUE_PRODUCT_SUPERVISOR_GRACE" => "1",
      "DIALOGUE_PRODUCT_SUPERVISOR_MAX_FAILURES" => "2",
      "DIALOGUE_PRODUCT_SUPERVISOR_STALE_AFTER" => "4"
    }
    Supervisor::Configuration.new(env.merge(overrides), arguments)
  end

  def test_configuration_refuses_wrong_environment_database_mount_and_unbounded_timing
    [
      { "RAILS_ENV" => "production" },
      { "RAILWAY_PROJECT_ID" => "not-authorized" },
      { "DIALOGUE_PRODUCT_PREVIEW_DB" => "turbo_chat_pro" },
      { "DIALOGUE_PRODUCT_SUPERVISOR_CONFIRM" => "0" },
      { "DIALOGUE_PRODUCT_PREVIEW_MOUNT" => "/other" },
      { "DIALOGUE_PRODUCT_PREVIEW_STATE_DIR" => "/isolated/../preview", "DIALOGUE_PRODUCT_PREVIEW_MOUNT" => "/isolated/../preview" },
      { "DIALOGUE_PRODUCT_SUPERVISOR_TIMEOUT" => "121" },
      { "DIALOGUE_PRODUCT_SUPERVISOR_STALE_AFTER" => "3" }
    ].each { |env| assert_raises(Supervisor::InvalidConfiguration) { configuration(env) } }
    assert_raises(Supervisor::InvalidConfiguration) { configuration({}, ["--force"]) }
    assert_equal 2, configuration.max_failures
  end

  def test_mount_guard_rejects_ancestor_and_symlink_without_creating_directory
    Dir.mktmpdir do |root|
      dir = File.join(root, "state")
      Dir.mkdir(dir, 0o700)
      assert Supervisor::Configuration.validate_mount!(dir, mountinfo: "1 2 0:1 / #{dir} rw - tmpfs tmpfs rw\n")
      assert_raises(Supervisor::InvalidConfiguration) do
        Supervisor::Configuration.validate_mount!(dir, mountinfo: "1 2 0:1 / #{root} rw - tmpfs tmpfs rw\n")
      end
      link = File.join(root, "link")
      File.symlink(dir, link)
      assert_raises(Supervisor::InvalidConfiguration) do
        Supervisor::Configuration.validate_mount!(link, mountinfo: "1 2 0:1 / #{link} rw - tmpfs tmpfs rw\n")
      end
      missing = File.join(root, "missing")
      assert_raises(Supervisor::InvalidConfiguration) { Supervisor::Configuration.validate_mount!(missing, mountinfo: "") }
      refute File.exist?(missing)
    end
  end

  def test_success_busy_timeout_staleness_and_bounded_retries
    time = 0.0
    statuses = []
    outcomes = [2, 0, 3, :timeout]
    starts = []
    runner = nil
    child = lambda do |**options|
      starts << time
      outcome = outcomes.shift
      if outcome == 0
        time += 5
        options.fetch(:heartbeat).call
      end
      outcome
    end
    runner = Supervisor::Runner.new(config: configuration, child: child, clock: -> { time },
      sleeper: ->(seconds) { time += seconds }, emit: ->(health) { statuses << health },
      wall_clock: -> { Time.utc(2026, 12, 12) })
    assert_equal 1, runner.run
    assert_equal 4, starts.size
    assert_operator starts[3] - starts[2], :>=, 2
    assert_equal :retry_exhausted, statuses.last[:status]
    assert statuses.any? { |h| h[:status] == :page_limit && h[:ready] }
    assert statuses.any? { |h| h[:status] == :stale && !h[:ready] }
    assert statuses.any? { |h| h[:status] == :sweep_complete && h[:ready] }
    assert statuses.any? { |h| h[:status] == :busy && !h[:ready] && h[:last_success_at] }
    assert statuses.any? { |h| h[:status] == :timeout && !h[:ready] }
    assert statuses.all? { |h| !h[:paid_authorized] && !h[:send_authorized] }
  end

  def test_configuration_block_stops_without_retry_and_stop_does_not_schedule_another_tick
    time = 0.0
    statuses = []
    calls = 0
    options = { config: configuration, clock: -> { time }, sleeper: ->(seconds) { time += seconds },
      emit: ->(health) { statuses << health } }
    runner = Supervisor::Runner.new(**options, child: ->(**) { calls += 1; 4 })
    assert_equal 4, runner.run
    assert_equal 1, calls
    assert_equal :configuration_blocked, statuses.last[:status]
    refute statuses.last[:ready]

    calls = 0
    runner = Supervisor::Runner.new(**options, child: lambda { |**|
      calls += 1
      runner.request_stop
      :stopped
    })
    assert_equal 0, runner.run
    assert_equal 1, calls
    assert_equal :stopped, statuses.last[:status]
    refute statuses.last[:ready]
    assert_nil statuses.last[:last_success_at]
  end

  def test_independent_child_exit_and_timeout_are_reaped
    clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
    sleeper = ->(seconds) { sleep(seconds) }
    args = { timeout: 1, grace: 1, stopping: -> { false }, heartbeat: -> {} }
    child = Supervisor::Child.new(command: [RbConfig.ruby, "-e", "exit 2"], clock: clock, sleeper: sleeper)
    assert_equal 2, child.call(**args)
    child = Supervisor::Child.new(command: [RbConfig.ruby, "-e", "sleep 30"], clock: clock, sleeper: sleeper)
    assert_equal :timeout, child.call(**args)
    started = clock.call
    assert_equal :stopped, child.call(**args.merge(timeout: 5, stopping: -> { clock.call - started >= 0.2 }))
  end
end
