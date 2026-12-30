# frozen_string_literal: true

# Real independent Ruby/PostgreSQL processes, synthetic CI database only.
# No production access, provider, paid action, or actual automated Send.
require "json"
require "timeout"
require "rbconfig"
require "tmpdir"

database = ARGV == ["supervisor_lifecycle"] ? "turbo_chat_product_preview" : "turbo_chat_dia3_process_drill"
abort "DIA3 process drill refused outside dedicated CI database" unless
  ENV["GITHUB_ACTIONS"] == "true" && ENV["RAILS_ENV"] == "test" &&
  ENV["DIA3_DRILL_DB"] == database &&
  ENV["DATABASE_URL"] == "postgresql://postgres:postgres@localhost:5432/#{database}" &&
  ENV["RUNNER_TEMP"]&.start_with?("/")

require_relative "../config/environment"

class Dia3ProcessDrill
  SCOPE_KEY = AiWorkspace::DialogueOfflineScope::ENV_KEY
  Child = Struct.new(:pid, :reader, :writer, :claim_backend_pid, keyword_init: true)

  def initialize(database)
    @db = ActiveRecord::Base.connection
    check!(Rails.env.test? && @db.select_value("SELECT current_database()") == database,
      "wrong database")
    check!(@db.select_value("SHOW server_version_num").to_i.between?(180_000, 189_999),
      "expected PostgreSQL 18")
    @children = []
  end

  def run
    check!(ENV[SCOPE_KEY].nil? && Message.count.zero? && AiDialogueSimulation.count.zero? &&
      AiDialogueSimulationEvent.count.zero? && AiUsageReservation.count.zero?, "not an empty drill database")
    seed_scope!
    ActiveRecord::Base.uncached do
      # A real writer killed before commit cannot leave a source, journal
      # or notification visible to another database session.
      killed = spawn_child("source_hold")
      frame = receive(killed)
      check!(frame.fetch("phase") == "source_ready", "source did not reach transaction barrier")
      hidden!(frame.fetch("message_id"))
      terminate(killed)
      hidden!(frame.fetch("message_id"))
      puts "DIA3_PROCESS_DRILL SOURCE_CRASH_ROLLBACK PASS"

      writer = spawn_child("source_hold")
      frame = receive(writer)
      check!(frame.fetch("phase") == "source_ready", "source not ready")
      first = frame.fetch("message_id")
      hidden!(first)
      command(writer, "commit")
      check!(receive(writer).fetch("phase") == "committed", "source not committed")
      finish(writer)
      check!(Message.exists?(first) && Notification.exists?(message_id: first), "committed source missing")
      check!(states(first) == %w[eligible queue_planned], "committed queue missing")
      second = source!("The same staging validation affects a second order; implementation is not yet authorized.").id
      check!(states(second) == %w[eligible queue_planned], "second queue missing")
      puts "DIA3_PROCESS_DRILL SOURCE_COMMIT_VISIBILITY PASS"

      settle_debounce!
      baseline = effects
      # Kill a worker after it has written a transition, but before COMMIT.
      crashed = spawn_child("worker_hold")
      frame = receive(crashed)
      check!(frame.fetch("phase") == "worker_ready" && frame.fetch("states") == ["context_planned"],
        "worker did not reach uncommitted transition")
      check!(states(first) == %w[eligible queue_planned], "uncommitted transition visible")
      terminate(crashed)
      check!(states(first) == %w[eligible queue_planned], "crashed worker transition survived")
      puts "DIA3_PROCESS_DRILL WORKER_CRASH_ROLLBACK PASS"

      # Hold the shared room row until both independent backends are
      # demonstrably waiting for a PostgreSQL lock, not merely started.
      workers = []
      Room.transaction do
        Room.lock.find(@room.id)
        workers = [spawn_child("worker_one"), spawn_child("worker_one")]
        frames = workers.map { |child| receive(child) }
        check!(frames.all? { |f| f.fetch("phase") == "contender_ready" }, "contender not ready")
        pids = frames.map { |f| f.fetch("backend_pid") }
        check!(pids.uniq.size == 2 && !pids.include?(backend_pid), "not independent database sessions")
        workers.each { |child| command(child, "run") }
        wait_for_locks!(pids)
      end
      transitions = workers.map do |child|
        frame = receive(child)
        check!(frame.fetch("phase") == "worker_done", "worker did not finish")
        finish(child)
        frame.fetch("states").sole
      end
      check!(transitions.sort == %w[context_planned policy_checked], "duplicate or missing transition")
      check!(states(first) == %w[eligible queue_planned context_planned policy_checked] &&
        states(second) == %w[eligible queue_planned], "FIFO or sequence violation")
      check!(run_worker == %w[context_planned policy_checked] && run_worker.empty?, "restart did not drain once")
      check!(states(second) == states(first) && effects == baseline, "unexpected worker side effect")
      puts "DIA3_PROCESS_DRILL CONCURRENT_FIFO_RESTART PASS"

      edited = source!("The staging POST /orders returns HTTP 422; the USD 1,200 estimate is not approved.")
      edited.update!(body: "The earlier staging reproduction was withdrawn; the estimate remains unapproved.")
      settle_debounce!
      baseline = effects
      check!(run_worker == ["failed"] && states(edited.id) == %w[eligible queue_planned failed],
        "changed source was advanced")
      check!(events(edited.id).last.reason == "permission_changed" && effects == baseline,
        "changed source stop or effects incorrect")

      revoked = source!("Please confirm the redacted staging request before suggesting a fix.")
      store = AiWorkspace::DialoguePolicyStore.new
      revoke_id = store.record_peer_consent!(actor: @peer, room: @room, owner_id: @owner.id,
        expected_revision: 1, expected_event_id: @grant, granted: false, confirmed: true)
      store.record_peer_consent!(actor: @peer, room: @room, owner_id: @owner.id,
        expected_revision: 1, expected_event_id: revoke_id, granted: true, confirmed: true)
      settle_debounce!
      baseline = effects
      check!(run_worker.empty? && states(revoked.id) == %w[eligible queue_planned],
        "old grant was rearmed")
      check!(effects == baseline && AiUsageReservation.count.zero?, "unexpected send, notification or spend")
      puts "DIA3_PROCESS_DRILL STALE_SOURCE_GRANT PASS"
      prove_atomic_claim!
      prove_owner_receipts!
      prove_product_intake!
      prove_product_dependency_intake!
      prove_product_remaining_dependencies!
      prove_product_worker!
      prove_product_worker_remaining_dependencies!
    end
    puts "DIA3_PROCESS_DRILL ALL PASS"
  ensure
    @children.each { |child| cleanup(child) }
    ENV.delete(SCOPE_KEY)
  end

  # Separate fresh CI database invocation; never re-run the 64 earlier
  # scenarios merely to exercise the new result lifecycle.
  def run_result_lifecycle
    check!(ENV[SCOPE_KEY].nil? && Message.count.zero? && AiDialogueSimulation.count.zero? &&
      AiDialogueSimulationEvent.count.zero? && AiUsageReservation.count.zero?, "not an empty result drill database")
    ActiveRecord::Base.uncached do
      grant = seed_product_scope!("product-result")
      activation = product_activate!(grant)
      first = source!("The redacted staging POST /orders returns HTTP 422 for zero quantity; no price is approved.")
      second = source!("The same staging validation affects a second request; no production change is approved.")
      first_run, second_run = [first, second].map { |source| AiDialogueSimulation.find_by!(source_message_id: source.id) }
      [first, second].each { |source| check_product_source!(source.id, activation, grant) }
      settle_debounce!
      planned = %w[eligible queue_planned context_planned policy_checked]
      check!(run_product_worker!.size == 4 && [first, second].all? { |source| states(source.id) == planned },
        "result sources were not durably planned")
      baseline = product_result_effects
      args = {actor: @owner, room: @room}
      evidence = AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(**args)
      check!(evidence.run_id == first_run.id, "wrong initial result FIFO head")

      # Crash AFTER the durable append, BEFORE the outer transaction commits.
      child = product_child("product_result_hold")
      frame = receive(child)
      check!(frame.fetch("phase") == "product_result_ready" &&
        frame.fetch("step") == [first_run.id, "awaiting_approval", 5, nil], "result crash barrier missing")
      check!(states(first.id) == planned, "uncommitted result visible")
      terminate(child)
      check!(states(first.id) == planned && product_result_effects == baseline, "crashed result survived")
      puts "DIA3_RESULT_DRILL RECORD_CRASH_ROLLBACK PASS"

      # Both children captured the same checked evidence before entering
      # the locked write. Exactly one can commit the sequence-5 result.
      frames = compete_product_results!("product_result_record", "run")
      check!(frames.count { |f| f["status"] == "blocked" } == 1 &&
        frames.count { |f| f["step"] == [first_run.id, "awaiting_approval", 5, nil] } == 1,
        "competing result record did not resolve exactly once")
      check!(states(first.id) == planned + ["awaiting_approval"] && states(second.id) == planned &&
        events(first.id).last.product_evidence_fingerprint == evidence.fingerprint &&
        product_result_effects == baseline, "result identity, FIFO or effects changed")
      puts "DIA3_RESULT_DRILL RECORD_COMPETITION PASS"

      # Fresh interpreters reconstruct only the committed result, not a
      # process-local cache or an implicit claim. Verify exact script text.
      expected_question = first_run.ai_dialogue_policy_revision.snapshot.configuration.script.evaluate(facts: {}).question
      read = invoke_product_result!("product_result_read", first_run.id)
      check!(read.fetch("status") == "ok" && read.fetch("result") ==
        [first_run.id, "awaiting_approval", 5, 1, first.id, "clarify", "request_clarified",
          expected_question, "missing_required_fact"], "restart read returned wrong result")
      check!(invoke_product_result!("product_result_discover", "run").fetch("identity") ==
        [first_run.id, 1, 5] && invoke_product_result!("product_result_record", "run").fetch("status") == "blocked" &&
        product_result_effects == baseline, "restart lost pending FIFO barrier")
      puts "DIA3_RESULT_DRILL RESTART_READ_PENDING_FIFO PASS"

      frames = compete_product_results!("product_result_discard", first_run.id)
      check!(frames.count { |f| f["status"] == "blocked" } == 1 &&
        frames.count { |f| f["step"] == [first_run.id, "escalated", 6, "human_takeover"] } == 1 &&
        states(first.id) == planned + %w[awaiting_approval escalated] &&
        events(first.id).find_by!(sequence: 5).product_evidence_fingerprint == evidence.fingerprint &&
        events(first.id).last.product_evidence_fingerprint.nil? &&
        invoke_product_result!("product_result_read", first_run.id).fetch("status") == "blocked" &&
        invoke_product_result!("product_result_discover", "run").fetch("identity").nil?,
        "competing discard lost immutable history or revived result")
      check!(invoke_product_result!("product_result_record", "run").fetch("step") ==
        [second_run.id, "awaiting_approval", 5, nil] && product_result_effects == baseline,
        "discard did not release next exact FIFO result")
      puts "DIA3_RESULT_DRILL DISCARD_COMPETITION_NEXT_FIFO PASS"

      # Read must actually wait behind a source editor and deny the
      # pre-transition binding after the edit commits.
      child = nil
      ActiveRecord::Base.transaction do
        second.update!(body: "Correction: the second staging reproduction is withdrawn; no price or implementation is approved.")
        child = product_child("product_result_read")
        ready = receive(child)
        check!(ready.fetch("phase") == "contender_ready", "result reader not ready")
        command(child, second_run.id)
        wait_for_product_lock!(ready.fetch("backend_pid"))
      end
      check!(finish_product_result!(child).fetch("status") == "blocked" &&
        invoke_product_result!("product_result_discover", "run").fetch("identity") == [second_run.id, 1, 5],
        "changed source disclosed result or hid pending identity")
      puts "DIA3_RESULT_DRILL READ_SOURCE_COMMIT_RACE PASS"

      after_edit = product_result_effects
      frames = compete_product_results!("product_result_retire", "run")
      check!(frames.count { |f| f["step"] == [second_run.id, "failed", 6, "permission_changed"] } == 1 &&
        frames.count { |f| f["status"] == "empty" } == 1 &&
        states(second.id) == planned + %w[awaiting_approval failed] &&
        invoke_product_result!("product_result_discover", "run").fetch("identity").nil? &&
        invoke_product_result!("product_result_retire", "run").fetch("status") == "empty" &&
        product_result_effects == after_edit, "stale retirement was duplicated or changed other effects")
      puts "DIA3_RESULT_DRILL RETIRE_COMPETITION_RESTART PASS"
    end
    puts "DIA3_RESULT_DRILL ALL PASS"
  ensure
    @children.each { |child| cleanup(child) }
    ENV.delete(SCOPE_KEY)
  end

  # Dedicated fresh CI database and private runner directory. No actual
  # deployment, scheduler, provider or paid generation.
  def run_checkpoint_lifecycle
    check!(ENV[SCOPE_KEY].nil? && Message.count.zero? && AiDialogueSimulation.count.zero? &&
      AiDialogueSimulationEvent.count.zero? && AiUsageReservation.count.zero?, "not an empty checkpoint drill database")
    ActiveRecord::Base.uncached do
      grant = seed_product_scope!("checkpoint-first")
      product_activate!(grant)
      first_key = [@room.id, @owner.id]
      first = source!("The staging POST /orders returns HTTP 422 for zero quantity; no price is approved.")
      grant = seed_product_scope!("checkpoint-second")
      product_activate!(grant)
      second_key = [@room.id, @owner.id]
      second = source!("A separate staging order fails validation; no deployment or estimate is approved.")
      check!((first_key <=> second_key) == -1, "unexpected scope ordering")
      settle_debounce!
      initial = %w[eligible queue_planned]
      progressed = initial + ["context_planned"]
      checked = progressed + ["policy_checked"]
      baseline = product_result_effects

      Dir.mktmpdir("dia3-checkpoint-", File.realpath(ENV.fetch("RUNNER_TEMP"))) do |directory|
        begin
          state_path = File.join(directory, AiWorkspace::DialogueProductCheckpoint::STATE_FILE)
          frame = invoke_checkpoint_child!("checkpoint_page", directory)
          check!(frame.fetch("status") == "page_limit" && frame.fetch("cursor") == first_key &&
            frame.fetch("progress") == 1 && states(first.id) == progressed && states(second.id) == initial,
            "first page did not persist exact cursor")
          saved = File.binread(state_path)
          check!(JSON.parse(saved).fetch("cursor") == first_key, "checkpoint cursor missing")
          puts "DIA3_CHECKPOINT_DRILL FIRST_PAGE_PERSISTED PASS"

          # Kill after the real runner committed the second scope, but
          # before the checkpoint replaces the first page cursor.
          held = spawn_child("checkpoint_hold", directory)
          ready = receive(held)
          check!(ready.fetch("phase") == "before_checkpoint_replace" &&
            ready.fetch("cursor").nil? && ready.fetch("progress") == 1 &&
            states(first.id) == progressed && states(second.id) == progressed &&
            File.binread(state_path) == saved, "crash boundary not reached")
          busy = invoke_checkpoint_child!("checkpoint_page", directory)
          check!(busy.fetch("status") == "busy" && busy.fetch("backend_pid") != ready.fetch("backend_pid") &&
            File.binread(state_path) == saved && states(second.id) == progressed,
            "independent competing checkpoint was not excluded")
          puts "DIA3_CHECKPOINT_DRILL COMPETING_PROCESS_BUSY PASS"
          terminate(held)
          check!(File.binread(state_path) == saved && states(second.id) == progressed &&
            product_result_effects == baseline, "crash lost committed work or checkpoint")
          puts "DIA3_CHECKPOINT_DRILL CRASH_AFTER_COMMIT_BEFORE_REPLACE PASS"

          restarted = invoke_checkpoint_child!("checkpoint_page", directory)
          check!(restarted.fetch("status") == "sweep_complete" && restarted.fetch("cursor").nil? &&
            restarted.fetch("progress") == 1 && states(second.id) == checked &&
            states(first.id) == progressed && JSON.parse(File.binread(state_path)).fetch("cursor").nil?,
            "restart failed to resume exact page or release lock")
          puts "DIA3_CHECKPOINT_DRILL RESTART_RESUMES_DURABLE_CURSOR PASS"

          # A completed sweep resets traversal; remaining first scope
          # gets its next step, checked second scope does not append.
          frame = invoke_checkpoint_child!("checkpoint_page", directory)
          check!(frame.fetch("cursor") == first_key && frame.fetch("progress") == 1 &&
            states(first.id) == checked, "next sweep starved first scope")
          frame = invoke_checkpoint_child!("checkpoint_page", directory)
          check!(frame.fetch("status") == "sweep_complete" && frame.fetch("checked") == 1 &&
            states(first.id) == checked && states(second.id) == checked &&
            product_result_effects == baseline, "restart sweep duplicated transition or external effects")
          puts "DIA3_CHECKPOINT_DRILL COMPLETE_SWEEP_NO_DUPLICATE_EFFECTS PASS"
        ensure
          @children.each { |child| cleanup(child) }
        end
      end
    end
    puts "DIA3_CHECKPOINT_DRILL ALL PASS"
  ensure
    @children.each { |child| cleanup(child) }
    ENV.delete(SCOPE_KEY)
  end

  # Separate CI-only database and real Linux bind mount; no test hook in
  # the supervisor or finite production entry point. Not a volume-loss drill.
  def run_supervisor_lifecycle
    require_relative "lib/dialogue_product_supervisor"
    check!(ENV[SCOPE_KEY].nil? && Message.count.zero? && AiDialogueSimulation.count.zero? &&
      AiDialogueSimulationEvent.count.zero? && AiUsageReservation.count.zero?, "not an empty supervisor drill database")
    root = File.realpath(ENV.fetch("RUNNER_TEMP"))
    directory = ENV.fetch("DIA3_SUPERVISOR_MOUNT")
    check!(File.dirname(directory) == root && File.basename(directory).start_with?("dia3-supervisor-") &&
      File.realpath(directory) == directory, "unexpected supervisor mount")
    DialogueProductPreviewSupervisor::Configuration.validate_mount!(directory)
    stat = File.stat(directory)
    check!(stat.uid == Process.euid && (stat.mode & 0o077).zero? && Dir.empty?(directory),
      "supervisor mount is not private and empty")

    ActiveRecord::Base.uncached do
      grant = seed_product_scope!("supervisor")
      product_activate!(grant)
      source = source!("The redacted staging POST /orders returns HTTP 422 for zero quantity; no price or deployment is approved.")
      settle_debounce!
      baseline = product_result_effects
      initial = %w[eligible queue_planned]
      progressed = initial + ["context_planned"]
      checked = progressed + ["policy_checked"]
      check!(states(source.id) == initial, "unexpected initial journal")
      state_path = File.join(directory, AiWorkspace::DialogueProductCheckpoint::STATE_FILE)
      lock_path = File.join(directory, AiWorkspace::DialogueProductCheckpoint::LOCK_FILE)

      # The actual supervisor must refuse to advance while an independent
      # process (this drill parent) owns the same private checkpoint flock.
      File.open(lock_path, File::RDWR | File::CREAT | File::NOFOLLOW, 0o600) do |lock|
        check!(lock.flock(File::LOCK_EX | File::LOCK_NB), "could not acquire checkpoint lock")
        with_supervisor(directory) do |pid, reader|
          frame = supervisor_health!(reader, "busy")
          check!(!frame.fetch("ready") && frame.fetch("last_success_at").nil? &&
            !File.exist?(state_path) && states(source.id) == initial && product_result_effects == baseline,
            "busy advanced state or claimed success")
          lock.flock(File::LOCK_UN)
          frame = supervisor_health!(reader, "sweep_complete")
          check!(frame.fetch("ready") && frame.fetch("last_success_at") &&
            states(source.id) == progressed && File.file?(state_path) &&
            JSON.parse(File.binread(state_path)).fetch("database") == "turbo_chat_product_preview" &&
            product_result_effects == baseline, "first successful tick failed")
          stop_supervisor!(pid, reader)
        end
      end
      puts "DIA3_SUPERVISOR_DRILL MOUNTED_BUSY_THEN_PROGRESS PASS"

      # Hold the real room row. The restarted supervisor's child must
      # actually be waiting on PostgreSQL before TERM is sent. No sleeps
      # used as a substitute for proof that the tick reached its lock.
      saved = File.binread(state_path)
      Room.transaction do
        Room.lock.find(@room.id)
        with_supervisor(directory) do |pid, reader|
          supervisor_health!(reader, "initializing")
          Timeout.timeout(25) do
            loop do
              @db.execute("SELECT pg_stat_clear_snapshot()")
              waiting = @db.select_value(<<~SQL).to_i
                SELECT count(*) FROM pg_stat_activity
                WHERE datname = current_database() AND pid <> pg_backend_pid()
                  AND wait_event_type = 'Lock'
              SQL
              break if waiting.positive?
              sleep 0.1
            end
          end
          stop_supervisor!(pid, reader)
          check!(File.binread(state_path) == saved && states(source.id) == progressed &&
            product_result_effects == baseline, "TERM changed committed state or cursor")
        end
      end
      puts "DIA3_SUPERVISOR_DRILL TERM_DURING_DATABASE_LOCK PASS"

      with_supervisor(directory) do |pid, reader|
        supervisor_health!(reader, "sweep_complete")
        check!(states(source.id) == checked && product_result_effects == baseline,
          "restart failed to advance next exact step")
        stop_supervisor!(pid, reader)
      end
      puts "DIA3_SUPERVISOR_DRILL RESTART_CONTINUES_JOURNAL PASS"

      # Invalid checkpoint is deterministic: no retry, no overwrite, no
      # fallback to empty state. Existing checkpoint permissions preserved.
      File.binwrite(state_path, "{invalid")
      with_supervisor(directory, expected_exit: 4) do |_pid, reader|
        frame = supervisor_health!(reader, "configuration_blocked")
        check!(!frame.fetch("ready") && frame.fetch("last_success_at").nil? &&
          File.binread(state_path) == "{invalid" && states(source.id) == checked &&
          product_result_effects == baseline, "corrupt checkpoint was accepted or replaced")
      end
      puts "DIA3_SUPERVISOR_DRILL CORRUPT_CHECKPOINT_FAIL_CLOSED PASS"
      puts "DIA3_SUPERVISOR_DRILL ALL PASS"
    end
  ensure
    ENV.delete(SCOPE_KEY)
  end

  def with_supervisor(directory, expected_exit: 0)
    reader, writer = IO.pipe
    env = {
      "DIALOGUE_PRODUCT_PREVIEW_DB" => "turbo_chat_product_preview",
      "DIALOGUE_PRODUCT_PREVIEW_CONFIRM" => "1",
      "DIALOGUE_PRODUCT_PREVIEW_STATE_DIR" => directory,
      "DIALOGUE_PRODUCT_PREVIEW_MOUNT" => directory,
      "DIALOGUE_PRODUCT_SUPERVISOR_CONFIRM" => "1",
      "DIALOGUE_PRODUCT_SUPERVISOR_INTERVAL" => "8",
      "DIALOGUE_PRODUCT_SUPERVISOR_TIMEOUT" => "35",
      "DIALOGUE_PRODUCT_SUPERVISOR_GRACE" => "1",
      "DIALOGUE_PRODUCT_SUPERVISOR_MAX_FAILURES" => "2",
      "DIALOGUE_PRODUCT_SUPERVISOR_STALE_AFTER" => "60"
    }
    pid = Process.spawn(env, RbConfig.ruby, File.expand_path("dialogue_product_supervisor.rb", __dir__),
      out: writer, err: File::NULL, close_others: true)
    writer.close
    yield pid, reader
    # A stopped supervisor exits 0; a corrupt configuration exits 4.
    status = Timeout.timeout(10) { Process.waitpid2(pid).last }
    pid = nil
    check!(status.exitstatus == expected_exit, "unexpected supervisor exit")
  ensure
    if pid
      begin
        Process.kill("TERM", pid)
        Timeout.timeout(5) { Process.waitpid(pid) }
      rescue Errno::ESRCH, Errno::ECHILD
        # Already exited.
      rescue Timeout::Error
        Process.kill("KILL", pid)
        Process.waitpid(pid)
      end
    end
    reader&.close
    writer&.close unless writer&.closed?
  end

  def supervisor_health!(reader, expected)
    Timeout.timeout(45) do
      loop do
        line = reader.gets
        check!(line && line.bytesize <= 1024, "missing or oversized supervisor health")
        frame = JSON.parse(line)
        check!(frame.keys.sort == %w[consecutive_failures last_success_at paid_authorized ready seconds_since_success send_authorized status] &&
          frame.fetch("paid_authorized") == false && frame.fetch("send_authorized") == false,
          "invalid or nonaggregate supervisor health")
        return frame if frame.fetch("status") == expected
        check!(!%w[configuration_blocked retry_exhausted stopped].include?(frame.fetch("status")),
          "unexpected terminal supervisor status")
      end
    end
  end

  def stop_supervisor!(pid, reader)
    Process.kill("TERM", pid)
    frame = supervisor_health!(reader, "stopped")
    check!(!frame.fetch("ready"), "stopped supervisor was ready")
  end

  # Product-shaped test claims use the existing shared ledger. No real
  # external request is issued. Independently booted children capture
  # their own canonical observation before contending for the write.
  def run_product_claim_lifecycle
    check!(ENV[SCOPE_KEY].nil? && Message.count.zero? && AiDialogueSimulation.count.zero? &&
      AiUsageReservation.count.zero?, "not an empty product claim database")
    ActiveRecord::Base.uncached do
      grant = seed_product_scope!("product-claim")
      product_activate!(grant)
      source = source!("The redacted staging POST /orders returns HTTP 422 for zero quantity; no price or production fix is approved.")
      settle_debounce!
      check!(run_product_worker!.size == 2 && states(source.id) == %w[eligible queue_planned context_planned policy_checked],
        "product claim source not checked")
      run = AiDialogueSimulation.find_by!(source_message_id: source.id)
      args = {actor: @owner, room: @room}
      readiness = AiWorkspace::DialogueProductAttemptReadiness.new
      baseline = product_claim_effects

      # Capture first, then commit a timestamp-bypassing body correction
      # while the independent claimant waits on the room writer.
      edited = product_claim_contender!("product_claim_one")
      prior = readiness.observe_next!(**args)
      check!(prior.status == :candidate_observed, "missing original candidate")
      Room.transaction do
        Room.lock.find(@room.id)
        source.update_columns(body: "Correction: further redacted staging evidence is needed; no estimate or implementation is approved.")
        command(edited, "run")
        wait_for_product_lock!(edited.claim_backend_pid)
        check!(AiUsageReservation.count.zero?, "claim visible before edit commit")
      end
      check!(finish_product_claim!(edited).fetch("status") == "blocked" &&
        AiUsageReservation.count.zero? && product_claim_effects == baseline, "changed evidence acquired hold")
      current = readiness.observe_next!(**args)
      check!(current.status == :candidate_observed && current.attempt_fingerprint == prior.attempt_fingerprint &&
        current.evidence_fingerprint != prior.evidence_fingerprint, "edit changed attempt identity")
      puts "DIA3_PRODUCT_CLAIM_DRILL STALE_EVIDENCE_RACE PASS"

      # Kill AFTER INSERT but BEFORE COMMIT in an independent interpreter.
      crashed = product_claim_contender!("product_claim_hold")
      command(crashed, "run")
      frame = receive(crashed)
      check!(frame.fetch("phase") == "product_claim_uncommitted" &&
        frame.fetch("status") == "product_test_reserved" && AiUsageReservation.count.zero?,
        "uncommitted product hold visible or missing")
      terminate(crashed)
      check!(AiUsageReservation.count.zero? && product_claim_effects == baseline &&
        readiness.observe_next!(**args) == current, "crashed claim survived or changed evidence")
      puts "DIA3_PRODUCT_CLAIM_DRILL CLAIM_CRASH_ROLLBACK PASS"

      # Both children hold the same original observation BEFORE we take
      # the parent room lock. Both wait on real PostgreSQL locks, then
      # exactly one commits. No timing-based substitute for contention.
      contenders = Array.new(2) { product_claim_contender!("product_claim_one") }
      pids = contenders.map { |child| child.claim_backend_pid }
      check!(pids.uniq.size == 2 && !pids.include?(backend_pid), "claim sessions not independent")
      Room.transaction do
        Room.lock.find(@room.id)
        contenders.each { |child| command(child, "run") }
        wait_for_locks!(pids)
        bind = ActiveRecord::Relation::QueryAttribute.new("ledger_key",
          AiWorkspace::PostgresUsageLedger::PG_LOCK_KEY, ActiveRecord::Type::Integer.new(limit: 8))
        check!(@db.select_value("SELECT pg_try_advisory_xact_lock($1)", "product claim lock order", [bind]) == true,
          "product claim obtained ledger lock before room lock")
        check!(AiUsageReservation.count.zero?, "contending claim visible before release")
      end
      results = contenders.map { |child| finish_product_claim!(child) }
      check!(results.map { |f| f.fetch("status") }.sort == %w[blocked product_test_reserved],
        "product claim competition did not yield exactly one hold")
      row = AiUsageReservation.sole
      check!(row.dialogue_simulation_id == run.id && row.user_id == @owner.id && row.room_id == @room.id &&
        row.operation_fingerprint == current.attempt_fingerprint &&
        row.product_evidence_fingerprint == current.evidence_fingerprint &&
        row.state == "reserved" && row.allocated_ticks == AiWorkspace::PostgresUsageLedger::REQUEST_TICKS &&
        row.actual_ticks.nil? && product_claim_effects == baseline, "wrong committed product claim")
      puts "DIA3_PRODUCT_CLAIM_DRILL CONCURRENT_EXACTLY_ONE PASS"

      # A new interpreter cannot create another claim after the first
      # writer exits. Nor can a generic reservation handle release it.
      restarted = product_child("product_claim_restart")
      frame = receive(restarted)
      check!(frame.fetch("phase") == "product_claim_restart" && frame.fetch("status") == "blocked" &&
        frame.fetch("backend_pid") != backend_pid, "restart was not denied independently")
      finish(restarted)
      ledger = AiWorkspace::PostgresUsageLedger.new
      forged = AiWorkspace::PostgresUsageLedger::Reservation.new(id: row.id,
        request_key_hash: row.request_key_hash, reserved_ticks: row.reserved_ticks, state: row.state)
      begin
        ledger.settle!(reservation: forged, cost_ticks: 0)
        raise "generic settlement accepted product hold"
      rescue AiWorkspace::Errors::BudgetExceeded
        # Expected; preserve the complete hold.
      end
      check!(AiUsageReservation.count == 1 && row.reload.state == "reserved" &&
        row.actual_ticks.nil? && product_claim_effects == baseline, "restart or settlement changed product hold")
      puts "DIA3_PRODUCT_CLAIM_DRILL RESTART_RETAINS_HOLD PASS"
    end
    puts "DIA3_PRODUCT_CLAIM_DRILL ALL PASS"
  ensure
    @children.each { |child| cleanup(child) }
    ENV.delete(SCOPE_KEY)
  end

  # P1-A2b: actual independent PostgreSQL claim transactions against the
  # guarded synthetic CI DB. Only Rails.env is simulated; no network calls.
  def run_live_claim_lifecycle(dispatch: false, delivery: false)
    check!(Message.count.zero? && AiDialogueSimulation.count.zero? && AiUsageReservation.count.zero?,
      "not an empty live claim drill database")
    require "minitest/mock"
    @owner = User.create!(email: "dia3-live-owner@example.test", password: "synthetic-password-123")
    @peer = User.create!(email: "dia3-live-peer@example.test", password: "synthetic-password-123")
    @room = Room.create_private_room([@owner, @peer], "private_#{[@owner.id, @peer.id].sort.join('_')}")
    [@owner, @peer].each { |user| AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant! }
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify redacted staging order validation. No price, deadline or production fix is approved.")
    ENV[AiWorkspace::DialoguePilotScope::ENV_KEY] = "#{@room.id}:#{@owner.id}:#{@peer.id}:#{'a' * 32}"
    ENV["XAI_API_KEY"] = "xai-synthetic-live-claim-drill-never-real"
    verifier = AiWorkspace::XaiAccountProfileVerifier
    catalog = {model_catalog_id: "grok-4.3", model_aliases: ["grok-4.3-latest"],
      model_fingerprint: "synthetic-live-claim-model", model_input_modalities: ["text"],
      model_output_modalities: ["text"],
      model_pricing: verifier::PRICE_FIELDS.to_h { |field| [field, 1] }.merge("unit" => "usd_cents_per_100m_tokens")}
    now = Time.current.utc.change(usec: 0)
    identity = {provider: "xai", model: "grok-4.3", verification_origin: "live_api",
      credential_fingerprint: verifier.credential_fingerprint(ENV.fetch("XAI_API_KEY")),
      provider_api_key_id: "synthetic-key", provider_user_id: "synthetic-user", provider_team_id: "synthetic-team",
      zdr_status: "zdr", api_key_acls: ["api-key:model:grok-4.3", "api-key:endpoint:*"],
      model_catalog_fingerprint: verifier.model_catalog_fingerprint_for(**catalog),
      verified_at: now, expires_at: now + 5.minutes}
    profile = AiDialogueProviderProfile.create!(**identity, **catalog,
      profile_fingerprint: verifier.profile_fingerprint_for(**identity))
    check!(profile.integrity_valid?, "synthetic profile integrity mismatch")
    args = {actor: @owner, room: @room}
    grant = source = newer = nil
    if dispatch == :faq
      assets = AiWorkspace::KnowledgeAssets.new
      @faq_question = "Which quantity is required?"
      @faq_answer = "Use at least one unit in staging."
      entry = assets.create!(actor: @owner, room: @room, text: "FAQ/1\nQ: #{@faq_question}\nA: #{@faq_answer}")
      @faq_entry = assets.share!(actor: @owner, room: @room, id: entry.id,
        expected_revision: entry.lock_version, confirmed: true)
    end
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      store = AiWorkspace::DialoguePolicyStore.new
      selection = {expected_revision: 0, preset: "clarify_and_handoff_v1", locale: "en",
        max_spend_ticks: 1_000_000_000, max_turns: 1, max_duration_seconds: 300,
        schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC",
          windows: (1..7).map { |day| [day, 0, 1440] }),
        goal_source: "room_instructions", use_instruction: true}
      review = store.review_pilot_preset!(**args, **selection)
      live = store.apply_pilot_preset!(**args, **selection, review_token: review.fetch(:review_token), confirmed: true)
      peer = store.record_pilot_peer_consent!(actor: @peer, room: @room, owner_id: @owner.id,
        expected_revision: live.revision, expected_event_id: nil, granted: true, confirmed: true)
      armed = store.set_pilot_intake_activation!(**args, expected_revision: live.revision,
        expected_consent_event_id: peer, expected_activation_event_id: nil, enabled: true, confirmed: true)
      # Test-only attestation in the guarded disposable database.
      AiWorkspace::DialoguePaidPeriod.new.activate!(**args, payment_reference_sha256: "a" * 64,
        evidence_sha256: "b" * 64, amount_minor: 100, currency: "USD", paid_at: Time.current - 1.minute,
        expires_at: Time.current + 1.day, max_total_ticks: 1_000_000_000, max_turns: 1,
        confirmation: AiWorkspace::DialoguePaidPeriod::CONFIRMATION)
      grant = AiWorkspace::DialogueLivePaidGrant.new.grant!(**args, expected_revision: live.revision,
        expected_activation_event_id: armed, expected_event_id: nil, expected_profile_fingerprint: profile.profile_fingerprint,
        max_total_ticks: 1_000_000_000, max_request_ticks: 1_000_000_000, max_turns: 1,
        expires_at: Time.current + 4.minutes, confirmed: true)
      settle_debounce!
      source = source!(@faq_question || "Staging POST /orders returns 422 for zero quantity; is this the documented validator?")
      newer = source!("Please clarify the validation rule only. No delivery estimate is approved.")
    end
    settle_debounce!
    queued = %w[eligible queue_planned]
    planned = %w[eligible queue_planned context_planned policy_checked generation_planned]
    check!(states(source.id) == queued && states(newer.id) == queued, "live source not queued")
    baseline = [Message.count, Notification.count, AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count]
    if dispatch
      run_live_dispatch_proof!(source, newer, baseline, mode: dispatch, delivery: delivery)
      return
    end

    crashed = live_claim_contender!("live_claim_hold")
    command(crashed, "run")
    frame = receive(crashed)
    check!(frame.fetch("phase") == "live_claim_uncommitted" && frame.fetch("status") == "claimed" &&
      AiUsageReservation.count.zero? && states(source.id) == queued, "partial live claim leaked before commit")
    terminate(crashed)
    check!(AiUsageReservation.count.zero? && states(source.id) == queued, "crashed live claim survived")
    puts "P1_LIVE_CLAIM_DRILL CRASH_ATOMIC_ROLLBACK PASS"

    contenders = Array.new(2) { live_claim_contender!("live_claim_one") }
    pids = contenders.map(&:claim_backend_pid)
    check!(pids.uniq.size == 2 && !pids.include?(backend_pid), "live claim sessions not independent")
    Room.transaction do
      Room.lock.find(@room.id)
      contenders.each { |child| command(child, "run") }
      wait_for_locks!(pids)
      check!(AiUsageReservation.count.zero? && states(source.id) == queued, "live claim visible while room locked")
    end
    statuses = contenders.map do |child|
      result = receive(child)
      check!(result.fetch("phase") == "live_claim_done", "claim child did not finish")
      finish(child)
      result.fetch("status")
    end
    check!(statuses.sort == %w[already_claimed claimed], "live competition did not yield exactly one claim")
    hold = AiUsageReservation.sole
    run = AiDialogueSimulation.find_by!(source_message_id: source.id)
    check!(hold.dialogue_simulation_id == run.id && hold.live_paid_grant_event_id == grant[:event_id] &&
      hold.state == "reserved" && hold.allocated_ticks == 1_000_000_000 && states(source.id) == planned &&
      states(newer.id) == queued, "wrong FIFO live claim")
    puts "P1_LIVE_CLAIM_DRILL CONCURRENT_FIFO_EXACTLY_ONE PASS"

    restarted = live_claim_contender!("live_claim_one")
    command(restarted, "run")
    frame = receive(restarted)
    check!(frame.fetch("status") == "already_claimed", "new interpreter reclaimed live hold")
    finish(restarted)
    check!(AiUsageReservation.count == 1 && hold.reload.state == "reserved" && states(source.id) == planned &&
      [Message.count, Notification.count, AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count] == baseline,
      "restart or claim generated external effects")
    puts "P1_LIVE_CLAIM_DRILL RESTART_RETAINS_HOLD PASS"
    ENV[AiWorkspace::PostgresUsageLedger::LIVE_INTENT_ENV] = "1"

    crashed_intent = live_claim_contender!("live_intent_hold")
    command(crashed_intent, "run")
    frame = receive(crashed_intent)
    check!(frame.fetch("phase") == "live_claim_uncommitted" && frame.fetch("status") == "live_intent_recorded" &&
      hold.reload.state == "reserved" && hold.live_dispatch_intent_at.nil?, "partial live intent leaked")
    terminate(crashed_intent)
    check!(hold.reload.state == "reserved" && hold.live_dispatch_intent_at.nil? &&
      hold.live_dispatch_request_hmac.nil? && hold.live_dispatch_evidence_fingerprint.nil?,
      "crashed live intent survived")
    puts "P1_LIVE_INTENT_DRILL CRASH_ATOMIC_ROLLBACK PASS"

    intents = Array.new(2) { live_claim_contender!("live_intent_one") }
    pids = intents.map(&:claim_backend_pid)
    check!(pids.uniq.size == 2 && !pids.include?(backend_pid), "live intent sessions not independent")
    Room.transaction do
      Room.lock.find(@room.id)
      intents.each { |child| command(child, "run") }
      wait_for_locks!(pids)
      check!(hold.reload.live_dispatch_intent_at.nil?, "live intent visible while room locked")
    end
    statuses = intents.map do |child|
      frame = receive(child)
      check!(frame.fetch("phase") == "live_claim_done", "live intent child did not finish")
      finish(child)
      frame.fetch("status")
    end
    check!(statuses.sort == %w[blocked live_intent_recorded], "live intent competition did not quarantine exactly once")
    hold.reload
    marker = hold.live_dispatch_intent_at
    request = hold.live_dispatch_request_hmac
    evidence = hold.live_dispatch_evidence_fingerprint
    check!(marker && marker == hold.uncertain_at && request&.match?(/\A[0-9a-f]{64}\z/) &&
      evidence&.match?(/\A[0-9a-f]{64}\z/) && hold.state == "uncertain" &&
      hold.actual_ticks.nil? && hold.allocated_ticks == hold.reserved_ticks, "wrong live intent binding")
    puts "P1_LIVE_INTENT_DRILL CONCURRENT_EXACTLY_ONE PASS"

    fresh = live_claim_contender!("live_intent_one")
    command(fresh, "run")
    frame = receive(fresh)
    check!(frame.fetch("status") == "blocked", "new interpreter repeated live intent")
    finish(fresh)
    check!(hold.reload.live_dispatch_intent_at == marker && hold.live_dispatch_request_hmac == request &&
      hold.live_dispatch_evidence_fingerprint == evidence && hold.state == "uncertain" &&
      AiUsageReservation.count == 1 && states(source.id) == planned && states(newer.id) == queued &&
      [Message.count, Notification.count, AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count] == baseline,
      "restart changed live intent or triggered external effects")
    puts "P1_LIVE_INTENT_DRILL RESTART_RETAINS_QUARANTINE PASS"
    puts "P1_LIVE_CLAIM_DRILL ALL PASS"
  ensure
    @children.each { |child| cleanup(child) }
    ENV.delete(AiWorkspace::DialoguePilotScope::ENV_KEY)
    ENV.delete("XAI_API_KEY")
    ENV.delete(AiWorkspace::PostgresUsageLedger::LIVE_INTENT_ENV)
    ENV.delete(AiWorkspace::DialogueLiveDispatch::ENV_KEY)
    ENV.delete(AiWorkspace::DialogueProductWorker::LIVE_ENV_KEY)
  end

  # Only this independently executed disposable-DB drill stubs the missing
  # admission verifier and injects an HTTP response into the real adapter.
  # Never set these gates or use this transport on a deployed database.
  def run_live_dispatch_proof!(source, newer, baseline, mode:, delivery: false)
    args = {actor: @owner, room: @room}
    ENV[AiWorkspace::PostgresUsageLedger::LIVE_INTENT_ENV] = "1"
    ENV[AiWorkspace::DialogueLiveDispatch::ENV_KEY] = "1"
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      ledger = AiWorkspace::PostgresUsageLedger.new
      worker = AiWorkspace::DialogueProductWorker.new
      if delivery == :worker
        worker_key = AiWorkspace::DialogueProductWorker::LIVE_ENV_KEY
        deny = lambda do |&action|
          begin
            action.call
            raise "invalid worker invocation accepted"
          rescue AiWorkspace::Errors::Unauthorized, AiWorkspace::Errors::InvalidSelection
            # Entry must reject before any action.
          end
        end
        ENV.delete(worker_key)
        deny.call { worker.run_live_once!(confirmed: true) }
        ENV[worker_key] = "1"
        deny.call { worker.run_live_once!(confirmed: false) }
        ActiveRecord::Base.transaction { deny.call { worker.run_live_once!(confirmed: true) } }
        scope_key = AiWorkspace::DialoguePilotScope::ENV_KEY
        saved_scope = ENV[scope_key]
        begin
          ENV[scope_key] = "malformed"
          deny.call { worker.run_live_once!(confirmed: true) }
        ensure
          ENV[scope_key] = saved_scope
        end
        check!(worker.run_live_once!(confirmed: true)[:status] == :admission_blocked &&
          AiUsageReservation.count.zero? && states(source.id) == %w[eligible queue_planned] &&
          states(newer.id) == %w[eligible queue_planned], "worker allocated despite real closed admission")
        puts "P1_LIVE_WORKER_DRILL DEFAULT_OFF_PRIMARY_SCOPE_PRECLAIM_DENIAL PASS"

        # Only the disposable drill can substitute already verified account
        # prerequisites. Keep the actual claim, locks and journal unchanged.
        gate = AiWorkspace::DialogueLiveDispatchAdmission.new
        claim = gate.stub(:verify_preclaim!, true) do
          AiWorkspace::DialogueLiveDispatchAdmission.stub(:new, gate) do
            worker.run_live_once!(confirmed: true)
          end
        end
        check!(claim[:status] == :claimed && !claim[:transport_entered] &&
          !claim[:paid_authorized] && !claim[:send_authorized], "worker did not claim exactly one action")
        hold = AiUsageReservation.sole
        check!(hold.state == "reserved" && hold.live_dispatch_intent_at.nil? &&
          states(source.id).last == "generation_planned", "claim tick entered dispatch")
      else
        claim = ledger.claim_next_pilot_attempt!(**args)
        check!(claim[:status] == :claimed, "dispatch drill missing claim")
        hold = AiUsageReservation.find(claim.fetch(:reservation_id))
      end
      observer = AiWorkspace::DialogueEvidenceObservation.new
      wire = observer.prepare_next_live_request!(**args)
      expected = wire.metadata.fetch(:request_hmac)
      run_args = args.merge(confirmed: true, expected_request_hmac: expected)
      dispatch = AiWorkspace::DialogueLiveDispatch.new

      denied = dispatch.run!(**run_args)
      check!(denied[:status] == :blocked && denied[:missing].include?(:account_billing_and_cap) &&
        !denied[:transport_entered] && hold.reload.state == "reserved" && hold.live_dispatch_intent_at.nil?,
        "unverified real admission was not denied before marker")
      puts "P1_LIVE_DISPATCH_DRILL REAL_GATE_FAIL_CLOSED PASS"
      if delivery == :worker
        retained = hold.reload.attributes
        blocked = worker.run_live_once!(confirmed: true)
        check!(blocked[:status] == :blocked && !blocked[:transport_entered] &&
          hold.reload.attributes == retained && AiUsageReservation.count == 1,
          "reserved worker bypassed exact dispatch admission")
      end

      # No caller can substitute a stale or unquoted request fingerprint.
      begin
        dispatch.run!(**run_args.merge(expected_request_hmac: "0" * 64))
        raise "incorrect exact request admitted"
      rescue AiWorkspace::Errors::InvalidSelection
        check!(hold.reload.live_dispatch_intent_at.nil?, "mismatched wire wrote intent")
      end

      # A receipt on a merely reserved hold must fail at the database,
      # even if a careless writer bypasses model callbacks.
      begin
        AiUsageReservation.transaction(requires_new: true) do
          hold.update_columns(live_response_observed_at: Time.current)
        end
        raise "partial receipt without committed intent accepted"
      rescue ActiveRecord::StatementInvalid
        check!(hold.reload.live_response_observed_at.nil?, "invalid receipt survived")
      end

      if mode == :recover
        child = spawn_child("live_response_hold", @room.id.to_s, @owner.id.to_s, "after_commit")
        frame = receive(child)
        check!(frame.fetch("phase") == "live_response_committed" && frame.fetch("backend_pid") != backend_pid &&
          hold.reload.state == "uncertain" && hold.live_response_receipt_hmac.present?, "receipt not committed")
        terminate(child)
        check!(hold.reload.actual_ticks.nil? && hold.allocated_ticks == hold.reserved_ticks, "partial settlement")
      elsif mode == :crash
        child = spawn_child("live_response_hold", @room.id.to_s, @owner.id.to_s)
        frame = receive(child)
        check!(frame.fetch("phase") == "live_response_uncommitted" &&
          frame.fetch("backend_pid") != backend_pid && hold.reload.state == "uncertain" &&
          hold.live_dispatch_request_hmac == expected && hold.live_response_observed_at.nil?,
          "receipt became visible before commit or intent was not durable")
        terminate(child)
        check!(hold.reload.live_response_observed_at.nil? && hold.live_response_receipt_hmac.nil? &&
          hold.state == "uncertain" && hold.allocated_ticks == hold.reserved_ticks && hold.actual_ticks.nil?,
          "receipt crash lost the full uncertain hold or leaked a partial receipt")
        begin
          dispatch.run!(**run_args)
          raise "crashed intent resumed"
        rescue AiWorkspace::Errors::InvalidSelection
          # The persisted intent is not a resume handle.
        end
        puts "P1_LIVE_RESPONSE_DRILL CRASH_BEFORE_RECEIPT_COMMIT PASS"
        # A worker restart with simulated preclaim prerequisites must still
        # never resume the older uncertain marker or claim the newer source.
        ENV[AiWorkspace::DialogueProductWorker::LIVE_ENV_KEY] = "1"
        retained = hold.reload.attributes
        gate = AiWorkspace::DialogueLiveDispatchAdmission.new
        restarted = gate.stub(:verify_preclaim!, true) do
          AiWorkspace::DialogueLiveDispatchAdmission.stub(:new, gate) do
            AiWorkspace::Providers::XaiResponses.stub(:new, ->(**) { raise "uncertain worker replayed transport" }) do
              worker.run_live_once!(confirmed: true)
            end
          end
        end
        check!(restarted[:status] == :blocked && !restarted[:transport_entered] &&
          AiUsageReservation.count == 1 && hold.reload.attributes == retained &&
          states(newer.id) == %w[eligible queue_planned], "worker lost uncertain FIFO barrier")
        puts "P1_LIVE_WORKER_DRILL UNCERTAIN_RESTART_NO_REPLAY_NO_NEW_CLAIM PASS"
      else
        with_live_fixture_adapter(wire, hold, stop: mode == :stop, overage: mode == :overage, retention: mode == :retention ? "disabled" : "enabled") do |calls, adapter_result|
          result = delivery == :worker ? worker.run_live_once!(confirmed: true) : dispatch.run!(**run_args)
          if mode == :stop
            check!(result[:status] == :quarantined && result[:receipt_recorded] && result[:response_observed] &&
              !result.key?(:response_hmac), "stopped scope exposed response or lost observation")
            ENV[AiWorkspace::DialogueLiveDispatch::ENV_KEY] = "1"
          elsif mode == :faq
            if delivery == :worker
              recorded = AiDialogueLiveOwnerProposal.find_by!(ai_usage_reservation_id: hold.id)
              check!(recorded.faq_hmac == wire.faq_hmac && recorded.status == "pending" &&
                !result.key?(:faq_hmac) && !result.key?(:request_hmac) && !result.key?(:response_hmac) &&
                worker.run_live_once!(confirmed: true)[:status] == :awaiting_owner_review && calls.call == 1,
                "worker leaked evidence or did not stop at owner review")
              review_result = {owner_proposal_id: recorded.id}
            else
              check!(result[:faq_hmac] == wire.faq_hmac, "exact FAQ match missing")
              review_result = result
            end
            check!(wire.faq_hmac.present? && result[:status] == :faq_planned &&
              result[:receipt_recorded] && !result[:result_access_authorized] &&
              !wire.body.include?(@faq_answer) && !result.inspect.include?(@faq_answer),
              "FAQ match missing or answer leaked")
            verify_owner_proposal_request_binding!(wire, hold)
            verify_owner_proposal_review!(review_result, verify_send_decision: !delivery)
          elsif mode == :retention
            check!(result[:status] == :quarantined && result[:receipt_recorded] && result[:response_observed] &&
              !result.key?(:response_hmac) && !result[:result_access_authorized] &&
              hold.reload.live_response_retention == "disabled", "retention mismatch exposed result or lost evidence")
          elsif mode == :overage
            check!(result[:status] == :quarantined && result[:receipt_recorded] && result[:response_observed] &&
              !result.key?(:response_hmac), "overage exposed response or lost observation")
          else
            check!(result[:status] == :handoff && result[:response_observed] && result[:receipt_recorded] &&
              result[:reason] == :missing_required_fact && !result.key?(:response_hmac) &&
              !result.key?(:request_hmac) && !result[:result_access_authorized],
              "unsupported live response escaped handoff")
            verify_live_operator_handoff!(result)
            puts "P1_LIVE_RESPONSE_DRILL SOURCE_BOUND_HANDOFF PASS"
          end
          check!(!result[:settlement_authorized] && !result[:send_authorized] && !result[:retry_authorized] &&
            !result[:provider_provenance_verified] && calls.call == 1, "observation granted authority")
          hold.reload
          expected_status = mode == :overage ? "reported_cost_exceeds_reservation" : "structure_observed"
          expected_cost = mode == :overage ? hold.reserved_ticks + 1 : 7_000_000
          check!(hold.live_response_observed_at && hold.live_response_observed_at >= hold.live_dispatch_intent_at &&
            hold.live_response_origin == (mode == :stop ? "fixture_transport" : "http_observed") && hold.live_response_status == expected_status &&
            hold.live_response_receipt_hmac&.match?(/\A[0-9a-f]{64}\z/) &&
            hold.live_provider_response_id_hmac&.match?(/\A[0-9a-f]{64}\z/) &&
            (mode == :overage ? hold.live_structured_response_hmac.nil? : hold.live_structured_response_hmac&.match?(/\A[0-9a-f]{64}\z/)) &&
            [hold.live_response_input_tokens, hold.live_response_output_tokens, hold.live_response_cost_ticks] ==
              [400, 80, expected_cost] && AiWorkspace::DialoguePaidRequestBinding.live_response_observation_integrity_valid?(hold),
            "durable receipt metadata missing")
          # Even an out-of-band metadata change is detectable, without
          # promoting local integrity to provider/billing provenance.
          AiUsageReservation.transaction(requires_new: true) do
            hold.update_columns(live_response_input_tokens: 401)
            check!(!AiWorkspace::DialoguePaidRequestBinding.live_response_observation_integrity_valid?(hold.reload),
              "mutated receipt still verified")
            raise ActiveRecord::Rollback
          end
          hold.reload
          unless mode == :stop
            verify_live_exchange_storage!(hold)
          else
            check!(hold.live_tls_exchange_hmac.nil?, "fixture acquired TLS evidence")
          end
          immutable = hold.live_response_receipt_hmac
          check!(!hold.update(live_response_receipt_hmac: "0" * 64) &&
            hold.reload.live_response_receipt_hmac == immutable, "receipt identity was mutable")
          begin
            ledger.record_live_pilot_response_observation!(prepared: wire, result: adapter_result.call)
            raise "duplicate receipt write admitted"
          rescue AiWorkspace::Errors::BudgetExceeded
            check!(hold.reload.live_response_receipt_hmac == immutable, "receipt overwrite")
          end
          begin
            AiWorkspace::DialogueLiveDispatch.new.run!(**run_args)
            raise "persisted intent resumed"
          rescue AiWorkspace::Errors::InvalidSelection
            check!(calls.call == 1, "replayed intent reached transport")
          end
        end
        # A fresh process must see the accounting outcome.
        reader = spawn_child("live_response_read", hold.id.to_s)
        persisted = receive(reader)
        finish(reader)
        check!(persisted.fetch("receipt_hmac") == hold.reload.live_response_receipt_hmac &&
          persisted.fetch("state") == (mode == :stop ? "uncertain" : "settled") &&
          persisted.fetch("full_hold") == (mode == :stop) && persisted.fetch("integrity_valid"),
          "independent process lost recorded receipt")
        label = {stop: "STOP_AFTER_RESPONSE_RETAINS_RECEIPT", overage: "OVERAGE_RETAINS_REPORTED_COST",
          faq: "FAQ_EXACT_OWNER_MATCH", retention: "RETENTION_MISMATCH_QUARANTINED", ok: "COMMITTED_RECEIPT_NO_REPLAY"}.fetch(mode)
        puts "P1_LIVE_RESPONSE_DRILL #{label} PASS"
      end
      hold.reload
      handle = AiWorkspace::PostgresUsageLedger::Reservation.new(id: hold.id,
        request_key_hash: hold.request_key_hash, reserved_ticks: hold.reserved_ticks, state: "uncertain")
      begin
        ledger.settle!(reservation: handle, cost_ticks: 0)
        raise "generic settlement refunded live response hold"
      rescue AiWorkspace::Errors::BudgetExceeded
        # Only the separately verified accounting method can settle.
      end
      hold.reload
      if %i[ok overage retention faq].include?(mode)
        check!(hold.state == "settled" && hold.allocated_ticks == hold.live_response_cost_ticks &&
          hold.actual_ticks == hold.live_response_cost_ticks, "dispatch did not settle exactly")
      else
        check!(hold.state == "uncertain" && hold.allocated_ticks == hold.reserved_ticks && hold.actual_ticks.nil?,
          "unverified dispatch lost its hold")
      end
      if %i[stop overage retention crash].include?(mode)
        check!(AiWorkspace::DialogueSimulationJournal.new.observe_next_pilot_settled_candidate!(**args).nil?,
          "unsettled, overage, stopped or retention-mismatched receipt reached delivery preparation")
      end
      check!(states(source.id).last == "generation_planned" &&
        states(newer.id) == %w[eligible queue_planned] && AiUsageReservation.count == 1 &&
        [Message.count, Notification.count, AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count] == baseline,
        "dispatch rehearsal settled, sent or advanced unrelated state")
      puts "P1_LIVE_DISPATCH_DRILL EXACT_COMMITTED_WIRE_NO_REPLAY PASS"
      verify_exact_live_settlement!(ledger, wire, hold, mode)
      verify_faq_revisions!(wire) if mode == :faq && !delivery
      check!(states(source.id).last == "generation_planned" && states(newer.id) == %w[eligible queue_planned] &&
        [Message.count, Notification.count, AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count] == baseline,
        "accounting changed product state or delivered a message")
      verify_live_operator_handoff_closure!(source, newer, hold) if mode == :ok
      if delivery == :worker
        verify_live_worker_reply!(source, newer, hold)
      elsif delivery
        verify_live_reply_commit!(source, newer, hold)
      end
    end
  end

  # The same actual adapter parses the fake HTTP envelope in every drill.
  # Capture its typed result without issuing a second request.
  def verify_exact_live_settlement!(ledger, wire, hold, mode)
    receipt = hold.live_response_receipt_hmac || "0" * 64
    attempt = ->(mac) { ledger.settle_live_pilot_response!(prepared: wire, expected_receipt_hmac: mac) }
    rejected = lambda do |mac|
      begin
        attempt.call(mac)
        raise "invalid live settlement accepted"
      rescue AiWorkspace::Errors::BudgetExceeded
        check!(hold.reload.state == "uncertain" && hold.actual_ticks.nil? && hold.allocated_ticks == hold.reserved_ticks,
          "rejected settlement altered the hold")
      end
    end
    if %i[stop crash].include?(mode)
      rejected.call(receipt)
      puts "P1_LIVE_SETTLEMENT_DRILL NO_NATIVE_RECEIPT_REJECTED PASS"
      return
    end

    if %i[ok overage retention faq].include?(mode)
      snapshot = hold.attributes
      replay = attempt.call(receipt)
      check!(replay[:already_settled] && replay[:overage] == (mode == :overage) && hold.reload.attributes == snapshot,
        "dispatch charged twice")
      check!(!hold.update(state: "uncertain", actual_ticks: nil, allocated_ticks: hold.reserved_ticks, settled_at: nil) &&
        hold.reload.attributes == snapshot, "settled hold reopened")
      puts "P1_LIVE_SETTLEMENT_DRILL #{mode.to_s.upcase} AUTO_EXACT_NO_REPLAY PASS"
      return
    end
    rejected.call("0" * 64)
    cost = hold.live_response_cost_ticks
    hold.update_columns(live_response_cost_ticks: cost + 1)
    rejected.call(receipt)
    hold.update_columns(live_response_cost_ticks: cost)
    begin
      AiUsageReservation.transaction(requires_new: true) do
        hold.update_columns(state: "settled", actual_ticks: cost - 1, allocated_ticks: cost - 1, settled_at: Time.current)
      end
      raise "database accepted a discounted live settlement"
    rescue ActiveRecord::StatementInvalid => error
      check!(error.message.include?("usage_live_dispatch_intent"), "wrong settlement constraint")
    end
    recovery = -> { ledger.recover_live_pilot_settlement!(reservation_id: hold.id, expected_receipt_hmac: receipt) }
    legacy = AiWorkspace::DialoguePaidRequestBinding.live_response_observation_hmac(hold, legacy: true)
    hold.update_columns(live_response_receipt_hmac: legacy)
    begin
      ledger.recover_live_pilot_settlement!(reservation_id: hold.id, expected_receipt_hmac: legacy)
      raise "legacy receipt accepted for recovery without the prepared request"
    rescue AiWorkspace::Errors::BudgetExceeded
      check!(hold.reload.state == "uncertain", "legacy scope settled")
    end
    hold.update_columns(live_response_receipt_hmac: receipt)
    original_day = hold.day_utc
    # Simulate out-of-band database drift, bypassing the model's attr_readonly.
    allocation = AiUsageReservation.where(id: hold.id)
    check!(allocation.update_all(day_utc: original_day - 1) == 1, "missing test allocation")
    begin
      recovery.call
      raise "changed accounting scope accepted"
    rescue AiWorkspace::Errors::BudgetExceeded
      check!(hold.reload.state == "uncertain", "changed scope settled")
    end
    check!(allocation.update_all(day_utc: original_day) == 1, "failed to restore test allocation")
    hold.reload
    result = recovery.call
    check!(result[:status] == :settled && !result[:already_settled] && result[:actual_ticks] == cost &&
      result[:overage] == (mode == :overage) && !result[:send_authorized] && !result[:retry_authorized] &&
      !result[:result_access_authorized] && !result[:paid_authorized], "incorrect settlement outcome")
    check!(hold.reload.state == "settled" && hold.actual_ticks == cost && hold.allocated_ticks == cost &&
      hold.settled_at >= hold.live_response_observed_at, "actual spend was lost")
    snapshot = hold.attributes
    check!(recovery.call[:already_settled] && attempt.call(receipt)[:already_settled] && hold.reload.attributes == snapshot, "settlement replay wrote twice")
    check!(!hold.update(state: "uncertain", actual_ticks: nil, allocated_ticks: hold.reserved_ticks, settled_at: nil) &&
      hold.reload.attributes == snapshot, "settled hold reopened")
    puts "P1_LIVE_SETTLEMENT_DRILL #{mode.to_s.upcase} EXACT_NO_REPLAY PASS"
  end

  def verify_live_exchange_storage!(hold)
    AiUsageReservation.transaction(requires_new: true) do
      hold.update_columns(live_response_retention: "missing")
      check!(!AiWorkspace::DialoguePaidRequestBinding.live_response_observation_integrity_valid?(hold.reload),
        "changed retention label verified")
      raise ActiveRecord::Rollback
    end
    hold.reload
    check!(hold.live_tls_peer_sha256 == "a" * 64 && hold.live_tls_body_hmac.present? &&
      hold.live_tls_exchange_hmac.present?, "missing native exchange proof")
    check!(!hold.update(live_tls_exchange_hmac: "b" * 64), "exchange proof mutable")
    hold.reload
    AiUsageReservation.transaction(requires_new: true) do
      hold.update_columns(live_tls_peer_sha256: "c" * 64)
      check!(!AiWorkspace::DialoguePaidRequestBinding.live_response_observation_integrity_valid?(hold.reload),
        "altered TLS proof verified")
      raise ActiveRecord::Rollback
    end
    hold.reload
    begin
      AiUsageReservation.transaction(requires_new: true) { hold.update_columns(live_tls_body_hmac: nil) }
      raise "partial TLS proof persisted"
    rescue ActiveRecord::StatementInvalid => error
      check!(error.message.include?("usage_live_tls_evidence"), "unexpected partial proof error")
    end
    duplicate = hold.reload.attributes.except("id").merge("request_key_hash" => "e" * 64,
      "dialogue_simulation_id" => hold.dialogue_simulation_id + 100_000)
    begin
      AiUsageReservation.transaction(requires_new: true) { AiUsageReservation.insert_all!([duplicate]) }
      raise "provider response reused across reservations"
    rescue ActiveRecord::RecordNotUnique => error
      check!(error.message.include?("idx_usage_unique_native_response"), "wrong replay constraint")
    end
    puts "P1_LIVE_RESPONSE_DRILL TLS_INTEGRITY_AND_REPLAY PASS"
  end

  # A recomputed FAQ receipt for an unrelated digest is internally consistent
  # but is not bound to the actual settled request. Refuse before touching
  # the candidate writer even if an exact candidate already exists.
  def verify_owner_proposal_request_binding!(wire, hold)
    wrong = wire.binding.fetch(:request_hmac) == ("f" * 64) ? "e" * 64 : "f" * 64
    policy = AiDialoguePolicyRevision.find(wire.scope.fetch(:policy_id))
    match = @room.with_lock do
      AiWorkspace::DialogueLiveFaq.match!(room: @room, actor: @owner,
        receipt: policy.snapshot.configuration.knowledge_receipt,
        question: wire.faq_match.question, request_hmac: wrong)
    end
    check!(match && match.hmac != wire.faq_hmac && match.answer == wire.faq_match.answer,
      "mismatched request probe did not construct a different FAQ receipt")
    alternate = AiWorkspace::DialogueLiveRequestBinding::Prepared.new(
      body: wire.body, scope: wire.scope, binding: wire.binding.merge(request_hmac: wrong).freeze,
      metadata: wire.metadata.merge(request_hmac: wrong).freeze,
      script: wire.script, source_message_id: wire.source_message_id, faq_match: match)
    before = AiDialogueLiveOwnerProposal.count
    writer = ->(*, **) { raise "wrong request reached FAQ proposal writer" }
    canonical_store = AiWorkspace::DialogueLiveOwnerProposalStore.new
    AiDialogueLiveOwnerProposal.stub(:create_or_find_by!, writer) do
      begin
        canonical_store.record!(actor: @owner, room: @room, prepared: alternate,
          response_hmac: hold.reload.live_structured_response_hmac)
        raise "mismatched request admitted"
      rescue AiWorkspace::Errors::InvalidSelection
        check!(AiDialogueLiveOwnerProposal.count == before, "mismatched proposal persisted")
      end
    end
    puts "P1_OWNER_PROPOSAL_DRILL REQUEST_HMAC_MISMATCH_REJECTED_BEFORE_WRITE PASS"
  end

  def verify_owner_proposal_review!(result, verify_send_decision: true)
    proposal_id = result.fetch(:owner_proposal_id)
    inbox = AiWorkspace::DialogueLiveOwnerProposalInbox.new
    candidate = inbox.list!(actor: @owner, room: @room).find { |item| item.fetch(:id) == proposal_id }
    check!(candidate && candidate.fetch(:status) == "pending" &&
      candidate.fetch(:candidate_body) == @faq_answer &&
      !candidate.fetch(:paid_authorized) && !candidate.fetch(:send_authorized),
      "exact durable FAQ proposal was not available to its owner")

    effects_before = [Message.count, Notification.count, AiUsageReservation.count,
      AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count]
    begin
      inbox.prepare_delivery!(actor: @owner, room: @room, proposal_id: proposal_id)
      raise "pending proposal reached delivery preparation"
    rescue AiWorkspace::Errors::InvalidSelection
      # Explicit owner review is necessary, but not sufficient for Send.
    end
    accepted = inbox.decide!(actor: @owner, room: @room, proposal_id: proposal_id,
      decision: "accept", expected_status: "pending")
    check!(accepted.fetch(:status) == "accepted" &&
      accepted.fetch(:candidate_body) == @faq_answer &&
      !accepted.fetch(:paid_authorized) && !accepted.fetch(:send_authorized),
      "owner acceptance granted authority or changed candidate")

    begin
      inbox.decide!(actor: @owner, room: @room, proposal_id: proposal_id,
        decision: "reject", expected_status: "pending")
      raise "accepted owner proposal allowed a second decision"
    rescue AiWorkspace::DialogueLiveOwnerProposalInbox::Conflict
      # The row lock and expected pending state reject a competing/replayed decision.
    end

    check!(AiDialogueLiveOwnerProposal.find(proposal_id).status == "accepted" &&
      effects_before == [Message.count, Notification.count, AiUsageReservation.count,
        AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count],
      "owner review created a message, notification, receipt, transport event or spend")
    puts "P1_OWNER_PROPOSAL_DRILL EXACT_OWNER_ACCEPT_NO_SEND_NO_SPEND PASS"
    verify_owner_delivery_preparation!(inbox, proposal_id)
    verify_live_send_decision!(inbox, proposal_id) if verify_send_decision
  end

  # Synthetic native receipt only: exercise the real canonical policy,
  # FIFO and settlement checks. Nothing here grants authority or sends.
  def verify_owner_delivery_preparation!(inbox, proposal_id)
    args = {actor: @owner, room: @room, proposal_id: proposal_id}
    proposal = AiDialogueLiveOwnerProposal.find(proposal_id)
    hold = proposal.ai_usage_reservation
    run = proposal.ai_dialogue_simulation
    baseline = -> { [Message.count, Notification.count, AiUsageReservation.count,
      AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count,
      AiDialogueSimulationEvent.count, hold.reload.attributes, proposal.reload.attributes] }
    before = baseline.call
    prepared = inbox.prepare_delivery!(**args)
    check!(prepared[:status] == :awaiting_send_authority &&
      prepared[:delivery_hmac]&.match?(/\A[0-9a-f]{64}\z/) &&
      !prepared[:paid_authorized] && !prepared[:send_authorized] && !prepared[:retry_authorized] &&
      prepared.keys.sort == %i[delivery_hmac paid_authorized retry_authorized send_authorized status] &&
      !prepared.inspect.include?(@faq_answer) && inbox.prepare_delivery!(**args) == prepared,
      "accepted FAQ not bound to a deterministic non-authorizing delivery identity")

    denied = lambda do |**changed|
      begin
        inbox.prepare_delivery!(**args.merge(changed))
        raise "invalid delivery preparation succeeded"
      rescue AiWorkspace::Errors::InvalidSelection, AiWorkspace::Errors::Unauthorized
        # Refused before any message, journal or notification write.
      end
    end
    denied.call(proposal_id: proposal_id + 1)
    denied.call(actor: User.find(run.ai_dialogue_policy_revision.peer_id))
    [AiWorkspace::DialogueLiveDispatch::ENV_KEY, AiWorkspace::PostgresUsageLedger::LIVE_INTENT_ENV].each do |key|
      previous = ENV[key]
      begin
        ENV.delete(key)
        denied.call
      ensure
        ENV[key] = previous
      end
    end

    # Scope-bound receipt integrity and source version are independent
    # checks; neither can be replaced by a still-accepted review row.
    ActiveRecord::Base.transaction(requires_new: true) do
      hold.update_columns(live_response_input_tokens: hold.live_response_input_tokens + 1)
      denied.call
      raise ActiveRecord::Rollback
    end
    ActiveRecord::Base.transaction(requires_new: true) do
      source = Message.find(run.source_message_id)
      source.update_columns(updated_at: source.updated_at + 1.second)
      denied.call
      raise ActiveRecord::Rollback
    end
    # Acceptance alone cannot bypass human takeover, even if an imported
    # or out-of-band owner message missed the normal activation pause.
    ActiveRecord::Base.transaction(requires_new: true) do
      # Direct test-only insert avoids invoking the human intake callback.
      now = Time.current
      Message.insert_all!([{room_id: @room.id, user_id: @owner.id, body: "Synthetic takeover",
        ai_assisted: false, origin: "manual", created_at: now, updated_at: now}])
      denied.call
      raise ActiveRecord::Rollback
    end
    check!(baseline.call == before && inbox.prepare_delivery!(**args) == prepared,
      "delivery preparation changed journal, ledger, owner review or delivery state")
    puts "P1_OWNER_DELIVERY_DRILL EXACT_SETTLED_FIFO_REVALIDATED_NO_SEND PASS"
  end

  # Separate owner decision, still no actual Send or extra spend.
  # Exercise the real canonical preparation; the provider is the existing
  # synthetic native fixture and the new switch exists only in this drill.
  def verify_live_send_decision!(inbox, proposal_id)
    actor, room = @owner, @room
    proposal = AiDialogueLiveOwnerProposal.find(proposal_id)
    peer = User.find(proposal.ai_dialogue_policy_revision.peer_id)
    prepared = inbox.prepare_delivery!(actor: actor, room: room, proposal_id: proposal_id)
    decisions = AiWorkspace::DialogueLiveSendDecisions.new
    key = AiWorkspace::DialogueLiveSendDecisions::ENV_KEY
    previous = ENV[key]
    grant_args = {actor: actor, room: room, proposal_id: proposal_id,
      expected_delivery_hmac: prepared.fetch(:delivery_hmac), confirmed: true}
    baseline = -> { [Message.count, Notification.count, AiUsageReservation.count,
      AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count,
      AiDialogueSimulationEvent.count, proposal.reload.attributes, proposal.ai_usage_reservation.reload.attributes] }
    before = baseline.call
    scope = AiDialogueLiveSendDecision.where(ai_dialogue_live_owner_proposal_id: proposal_id)
    denied = lambda do |&action|
      begin
        action.call
        raise "invalid independent Send decision succeeded"
      rescue AiWorkspace::Errors::InvalidSelection, AiWorkspace::Errors::Unauthorized,
        AiWorkspace::DialogueLiveSendDecisions::Conflict
        # Refused without any message, provider or journal progress.
      end
    end

    ENV.delete(key)
    denied.call { decisions.grant!(**grant_args) }
    ENV[key] = "1"
    denied.call { decisions.grant!(**grant_args.merge(confirmed: false)) }
    denied.call { decisions.grant!(**grant_args.merge(actor: peer)) }
    wrong = prepared.fetch(:delivery_hmac) == "e" * 64 ? "f" * 64 : "e" * 64
    denied.call { decisions.grant!(**grant_args.merge(expected_delivery_hmac: wrong)) }
    check!(scope.empty?, "denied separate decision persisted")

    grant = decisions.grant!(**grant_args)
    id = grant.fetch(:decision_id)
    check!(grant[:status] == :recorded && !grant[:send_authorized] &&
      !grant[:paid_authorized] && !grant[:retry_authorized] && scope.count == 1,
      "separate decision missing or exposed Send authority")
    observation = {actor: actor, room: room, proposal_id: proposal_id, expected_decision_id: id}
    denied.call { decisions.grant!(**grant_args) }
    denied.call { decisions.observe!(**observation.merge(expected_decision_id: id + 1)) }
    denied.call { decisions.observe!(**observation.merge(actor: peer)) }
    check!(decisions.observe!(**observation) == grant.merge(status: :current), "decision is not current")
    row = scope.find(id)
    check!(row.readonly?, "decision is mutable through model")
    ActiveRecord::Base.transaction(requires_new: true) do
      tampered = row.decision_hmac == "c" * 64 ? "d" * 64 : "c" * 64
      scope.where(id: id).update_all(decision_hmac: tampered)
      denied.call { decisions.observe!(**observation) }
      raise ActiveRecord::Rollback
    end
    ActiveRecord::Base.transaction(requires_new: true) do
      source = Message.find(proposal.source_message_id)
      source.update_columns(updated_at: source.updated_at + 1.second)
      denied.call { decisions.observe!(**observation) }
      raise ActiveRecord::Rollback
    end
    check!(decisions.observe!(**observation)[:status] == :current, "restored decision not current")

    ENV.delete(key)
    denied.call { decisions.observe!(**observation) }
    revoke_args = observation.merge(confirmed: true)
    denied.call { decisions.revoke!(**revoke_args.merge(actor: peer)) }
    revoked = decisions.revoke!(**revoke_args)
    check!(revoked[:status] == :revoked && scope.count == 2 &&
      scope.find(revoked.fetch(:decision_id)).previous_decision_id == id &&
      !revoked[:send_authorized], "decision revocation not durable")
    ENV[key] = "1"
    denied.call { decisions.observe!(**observation) }
    denied.call { AiWorkspace::DialogueSimulationJournal.new.commit_live_reply!(**revoke_args) }
    denied.call { decisions.grant!(**grant_args) }
    denied.call { decisions.revoke!(**revoke_args) }
    check!(scope.count == 2 && before == baseline.call,
      "separate decision changed journal, ledger, owner proposal or delivery state")
    puts "P1_LIVE_SEND_DECISION_DRILL EXACT_GRANT_REVOKE_NO_SEND_NO_SPEND PASS"
  ensure
    ENV[key] = previous if key
  end

  # Bounded worker uses only the settled synthetic native observation and
  # an independently recorded exact owner Send decision.
  def verify_live_worker_reply!(source, newer, hold)
    actor, room = @owner, @room
    worker = AiWorkspace::DialogueProductWorker.new
    run = AiDialogueSimulation.find_by!(source_message_id: source.id)
    proposal = AiDialogueLiveOwnerProposal.find_by!(ai_dialogue_simulation_id: run.id)
    key = AiWorkspace::DialogueLiveSendDecisions::ENV_KEY
    previous = ENV[key]
    counts = -> { [Message.count, Notification.count, AiDialogueOwnerReceipt.count,
      AiDialogueOwnerTransportEvent.count, AiDialogueSimulationEvent.count, AiUsageReservation.count] }
    before = counts.call
    accounting = hold.reload.attributes
    AiWorkspace::Providers::XaiResponses.stub(:new, ->(**) { raise "settled worker entered transport" }) do
      ENV.delete(key)
      check!(worker.run_live_once!(confirmed: true)[:status] == :send_disabled,
        "worker ignored separate Send switch")
      ENV[key] = "1"
      check!(worker.run_live_once!(confirmed: true)[:status] == :awaiting_send_decision &&
        AiDialogueLiveSendDecision.count.zero? && counts.call == before, "worker invented Send authority")
      prepared = AiWorkspace::DialogueLiveOwnerProposalInbox.new.prepare_delivery!(
        actor: actor, room: room, proposal_id: proposal.id)
      grant = AiWorkspace::DialogueLiveSendDecisions.new.grant!(actor: actor, room: room, proposal_id: proposal.id,
        expected_delivery_hmac: prepared.fetch(:delivery_hmac), confirmed: true)
      result = worker.run_live_once!(confirmed: true)
      check!(result[:status] == :committed && !result[:transport_entered] &&
        !result[:paid_authorized] && !result[:send_authorized] && !result[:retry_authorized],
        "worker failed exact authorized Send")
      journal = AiWorkspace::DialogueSimulationJournal.new.read_live_reply_commit!(
        actor: actor, room: room, proposal_id: proposal.id, expected_decision_id: grant.fetch(:decision_id))
      message = Message.find(journal.fetch(:message_id))
      entry = AiWorkspace::DialogueOwnerNotificationInbox.new.read_live(actor: actor, room: room)[:entries].sole
      expected_counts = before.zip([1, 1, 1, 0, 1, 0]).map { |a, b| a + b }
      check!(journal[:status] == :committed && entry[:message_id] == message.id &&
        entry[:receipt_status] == :pending && message.body == @faq_answer &&
        message.reply_to_id == source.id && message.ai_assisted? && message.origin == "ai_generated" &&
        Notification.where(message_id: message.id, user_id: @peer.id).one? &&
        AiDialogueLiveSendDecision.count == 1 && counts.call == expected_counts &&
        hold.reload.attributes == accounting && states(newer.id) == %w[eligible queue_planned],
        "worker reply, ordinary notification, owner receipt or no extra spend mismatch")
      # No cursor or replay handle: a fresh worker selects durable state.
      next_tick = AiWorkspace::DialogueProductWorker.new.run_live_once!(confirmed: true)
      check!(next_tick[:status] == :admission_blocked && counts.call == expected_counts &&
        hold.reload.attributes == accounting && states(newer.id) == %w[eligible queue_planned],
        "next tick replayed a committed reply or allocated another hold")
    end
    puts "P1_LIVE_WORKER_DRILL CLAIM_DISPATCH_REVIEW_EXACT_SEND_RECEIPT_ONCE PASS"
  ensure
    ENV[key] = previous if key
  end

  # Independent processes against the disposable PG18 fixture. The real
  # provider gate was denied above; this exercises only DB Send after the
  # already settled fake native observation and a distinct owner decision.
  def verify_live_reply_commit!(source, newer, hold)
    actor, room = @owner, @room
    run = AiDialogueSimulation.find_by!(source_message_id: source.id)
    proposal = AiDialogueLiveOwnerProposal.find_by!(ai_dialogue_simulation_id: run.id)
    decision_store = AiWorkspace::DialogueLiveSendDecisions.new
    journal = AiWorkspace::DialogueSimulationJournal.new
    key = AiWorkspace::DialogueLiveSendDecisions::ENV_KEY
    previous = ENV[key]
    ENV[key] = "1"
    prepared = AiWorkspace::DialogueLiveOwnerProposalInbox.new.prepare_delivery!(
      actor: actor, room: room, proposal_id: proposal.id)
    grant = decision_store.grant!(actor: actor, room: room, proposal_id: proposal.id,
      expected_delivery_hmac: prepared.fetch(:delivery_hmac), confirmed: true)
    decision_id = grant.fetch(:decision_id)
    observation = {actor: actor, room: room, proposal_id: proposal.id, expected_decision_id: decision_id}
    write = observation.merge(confirmed: true)
    counts = -> { [Message.count, Notification.count, AiDialogueOwnerReceipt.count,
      AiDialogueOwnerTransportEvent.count, AiDialogueSimulationEvent.count, AiUsageReservation.count] }
    before = counts.call
    accounting = hold.reload.attributes
    denied = lambda do |&action|
      begin
        action.call
        raise "invalid live reply committed"
      rescue AiWorkspace::Errors::Unauthorized, AiWorkspace::Errors::InvalidSelection,
        AiWorkspace::DialogueLiveSendDecisions::Conflict
        # No recovery handle or write authority.
      end
    end
    check!(journal.read_live_reply_commit!(**observation)[:status] == :not_committed,
      "uncommitted decision appeared delivered")
    ENV.delete(key)
    denied.call { journal.commit_live_reply!(**write) }
    ENV[key] = "1"
    denied.call { journal.commit_live_reply!(**write.merge(confirmed: false)) }
    denied.call { journal.commit_live_reply!(**write.merge(actor: @peer)) }
    denied.call { journal.commit_live_reply!(**write.merge(expected_decision_id: decision_id + 1)) }
    ActiveRecord::Base.transaction { denied.call { journal.commit_live_reply!(**write) } }
    check!(counts.call == before && hold.reload.attributes == accounting, "denied Send changed state")
    inbox = AiWorkspace::DialogueOwnerNotificationInbox.new
    owner = {actor: actor, room: room}
    check!(inbox.read_live(**owner)[:entries].empty?, "uncommitted reply appeared in owner inbox")

    # Kill a separate interpreter after the actual message, terminal event
    # and owner receipt INSERTs, but before the outer transaction commits.
    spawn_reply = lambda do |mode|
      child = spawn_child(mode, room.id.to_s, actor.id.to_s, proposal.id.to_s, decision_id.to_s)
      frame = receive(child)
      check!(frame.fetch("phase") == "live_reply_ready" && frame.fetch("backend_pid") != backend_pid,
        "reply process was not independent")
      child.claim_backend_pid = frame.fetch("backend_pid")
      child
    end
    crash = spawn_reply.call("live_reply_hold")
    command(crash, "run")
    frame = receive(crash)
    check!(frame.fetch("phase") == "live_reply_uncommitted" && counts.call == before,
      "uncommitted reply or owner receipt visible to another session")
    terminate(crash)
    check!(counts.call == before && states(source.id).last == "generation_planned" &&
      journal.read_live_reply_commit!(**observation)[:status] == :not_committed &&
      hold.reload.attributes == accounting, "crashed reply left partial effects")
    puts "P1_LIVE_REPLY_DRILL CRASH_BEFORE_COMMIT_ATOMIC_ROLLBACK PASS"

    contenders = Array.new(2) { spawn_reply.call("live_reply_one") }
    pids = contenders.map(&:claim_backend_pid)
    check!(pids.uniq.size == 2, "reply contention sessions shared a backend")
    Room.transaction do
      Room.lock.find(room.id)
      contenders.each { |child| command(child, "run") }
      wait_for_locks!(pids)
      check!(counts.call == before, "reply escaped canonical room lock")
    end
    results = contenders.map do |child|
      frame = receive(child)
      check!(frame.fetch("phase") == "live_reply_done", "reply contender did not finish")
      finish(child)
      frame.fetch("result")
    end
    check!(results.map { |item| item.fetch("status") }.sort == %w[already_committed committed] &&
      results.map { |item| item.fetch("message_id") }.uniq.one? &&
      results.map { |item| item.fetch("event_id") }.uniq.one? &&
      results.map { |item| item.fetch("owner_receipt_id") }.uniq.one?, "competing reply was duplicated")
    result = results.first
    message = Message.find(result.fetch("message_id"))
    event = AiDialogueSimulationEvent.find(result.fetch("event_id"))
    receipt = AiDialogueOwnerReceipt.find(result.fetch("owner_receipt_id"))
    expected_counts = before.zip([1, 1, 1, 0, 1, 0]).map { |a, b| a + b }
    check!(counts.call == expected_counts && message.room_id == room.id &&
      message.user_id == actor.id && message.reply_to_id == source.id && message.body == @faq_answer &&
      message.ai_assisted? && message.origin == "ai_generated" &&
      event.ai_dialogue_simulation_id == run.id && event.event == "commit_live_reply" &&
      event.state == "live_reply_committed" && event.sequence == 6 &&
      event.live_send_decision_id == decision_id && event.live_reply_message_id == message.id &&
      receipt.ai_dialogue_simulation_event_id == event.id && receipt.acknowledged_at.nil? &&
      states(newer.id) == %w[eligible queue_planned] && hold.reload.attributes == accounting &&
      AiDialoguePolicyRevision.find(run.ai_dialogue_policy_revision_id).ai_dialogue_consent_events.last.granted?,
      "exact atomic AI output, receipt, attribution or no-spend contract failed")
    check!(Notification.where(message_id: message.id, user_id: @peer.id).one?,
      "ordinary recipient notification was not recorded once")
    puts "P1_LIVE_REPLY_DRILL CONCURRENT_EXACT_REPLY_JOURNAL_OWNER_RECEIPT_ONCE PASS"

    # A new process reads the committed outcome with Send disabled.
    ENV.delete(key)
    reader = spawn_reply.call("live_reply_read")
    command(reader, "run")
    recovered = receive(reader)
    finish(reader)
    check!(recovered.fetch("phase") == "live_reply_done" &&
      recovered.fetch("result").fetch("message_id") == message.id &&
      recovered.fetch("result").fetch("status") == "committed" &&
      counts.call == expected_counts, "read-only restart lost committed output")
    # The owner inbox projects only the exact committed terminal event,
    # even with Send OFF. Explicit acknowledgement is a separate CAS;
    # a lost PATCH response is recovered with a read, never a replay.
    page = inbox.read_live(**owner, limit: 1)
    entry = page.fetch(:entries).sole
    check!(entry[:event_id] == event.id && entry[:receipt_id] == receipt.id &&
      entry[:message_id] == message.id && entry[:message_present] &&
      entry[:receipt_status] == :pending && entry[:external_delivery_status] == :not_attempted &&
      page[:next_event_id] == event.id && !page[:more_events] &&
      entry.keys.sort == %i[acknowledged_at committed_at event_id external_delivery_status message_id
        message_present paid_authorized receipt_id receipt_status retry_authorized send_authorized].sort &&
      !entry[:paid_authorized] && !entry[:send_authorized] && !entry[:retry_authorized] &&
      inbox.read_live(**owner, after_event_id: event.id)[:entries].empty? &&
      counts.call == expected_counts && receipt.reload.acknowledged_at.nil?,
      "live owner projection was not bounded exact read-only metadata")
    ack = owner.merge(event_id: event.id, expected_status: "pending", confirmed: true)
    denied.call { inbox.read_live(**owner.merge(actor: @peer)) }
    denied.call { inbox.read_live(**owner, limit: 21) }
    denied.call { inbox.read_live(**owner, after_event_id: -1) }
    denied.call { inbox.acknowledge_live!(**ack.merge(actor: @peer)) }
    denied.call { inbox.acknowledge_live!(**ack.merge(event_id: event.id + 1)) }
    denied.call { inbox.acknowledge_live!(**ack.merge(confirmed: false)) }
    denied.call { inbox.acknowledge_live!(**ack.merge(expected_status: "acknowledged")) }
    ActiveRecord::Base.transaction { denied.call { inbox.acknowledge_live!(**ack) } }
    scope_key = AiWorkspace::DialoguePilotScope::ENV_KEY
    saved_scope = ENV[scope_key]
    begin
      ENV.delete(scope_key)
      denied.call { inbox.read_live(**owner) }
      denied.call { inbox.acknowledge_live!(**ack) }
    ensure
      ENV[scope_key] = saved_scope
    end
    check!(receipt.reload.acknowledged_at.nil?, "denied acknowledgement modified receipt")
    # Exercise the actual cookie-authenticated Rails routes against these
    # committed signed rows (not a controller/inbox stub or browser fixture).
    acknowledged = verify_live_receipt_http!(room, event, receipt, page)
    check!(acknowledged[:receipt_status] == :acknowledged && acknowledged[:acknowledged_at].present? &&
      inbox.read_live(**owner)[:entries].sole == acknowledged &&
      acknowledged[:acknowledged_at] == receipt.reload.acknowledged_at.utc.iso8601(6),
      "owner acknowledgement was not durable")
    begin
      inbox.acknowledge_live!(**ack)
      raise "owner acknowledgement replay accepted"
    rescue AiWorkspace::DialogueSimulationJournal::Conflict
      check!(inbox.read_live(**owner)[:entries].sole == acknowledged,
        "owner acknowledgement replay changed receipt")
    end
    check!(counts.call == expected_counts && hold.reload.attributes == accounting,
      "owner inbox mutated message, transport, journal or accounting")
    puts "P1_LIVE_REPLY_DRILL OWNER_RECEIPT_SCOPED_READ_ACK_NO_SEND_NO_SPEND PASS"
    # A corrupted terminal signature must not permit history or another Send.
    mac = event.live_reply_hmac
    begin
      invalid_mac = mac == "e" * 64 ? "f" * 64 : "e" * 64
      AiDialogueSimulationEvent.where(id: event.id).update_all(live_reply_hmac: invalid_mac)
      denied.call { journal.read_live_reply_commit!(**observation) }
      denied.call { journal.commit_live_reply!(**write) }
      denied.call { inbox.read_live(**owner) }
      denied.call { inbox.acknowledge_live!(**ack) }
    ensure
      AiDialogueSimulationEvent.where(id: event.id).update_all(live_reply_hmac: mac)
    end
    denied.call { journal.commit_live_reply!(**write.merge(expected_decision_id: decision_id + 1)) }
    # A legitimate deletion must retain attribution and never regenerate.
    message.destroy!
    replay = journal.commit_live_reply!(**write)
    check!(replay[:status] == :already_committed && !replay[:message_present] &&
      replay[:message_id] == message.id && replay[:owner_receipt_id] == receipt.id &&
      !replay[:retry_authorized] && !Message.exists?(message.id) &&
      AiDialogueSimulationEvent.exists?(event.id) && AiDialogueOwnerReceipt.exists?(receipt.id) &&
      hold.reload.attributes == accounting, "deleted reply was recreated or attribution lost")
    deleted_entry = inbox.read_live(**owner)[:entries].sole
    check!(deleted_entry[:message_id] == message.id && !deleted_entry[:message_present] &&
      deleted_entry[:receipt_status] == :acknowledged &&
      deleted_entry[:acknowledged_at] == acknowledged[:acknowledged_at],
      "owner projection lost deleted-message attribution or acknowledgement")
    puts "P1_LIVE_REPLY_DRILL RESTART_TAMPER_DELETION_NO_REPLAY PASS"
  ensure
    ENV[key] = previous if key
  end

  # Runs only inside the existing guarded PG18 CI drill under the simulated
  # production boundary. The app is booted in test mode; real Devise password
  # login and CookieStore middleware are used, not Warden test helpers.
  # Test-environment CSRF settings are unchanged; this is authenticated
  # HTTP route/journal proof, not production TLS/CSRF/provider acceptance.
  def verify_live_receipt_http!(room, event, receipt, expected_page)
    require "action_dispatch/testing/integration"
    routes = Rails.application.routes.url_helpers
    index = routes.room_ai_live_owner_receipts_path(room)
    acknowledge = routes.acknowledge_room_ai_live_owner_receipt_path(room, event.id)
    payload = {receipt: {confirmed: true, expected_status: "pending"}}
    json = ->(value) { JSON.parse(value.to_json) }

    session = lambda do |actor = nil|
      client = ActionDispatch::Integration::Session.new(Rails.application)
      client.https!
      if actor
        # Synthetic fixture password, established by run_live_claim_lifecycle.
        client.post(routes.user_session_path, params: {
          user: {email: actor.email, password: "synthetic-password-123"}
        })
        check!([302, 303].include?(client.response.status), "HTTP fixture login did not redirect")
      end
      client
    end

    request = lambda do |client, verb, url, status, params = {}, private_response = true|
      if verb == :get
        # Match the browser: GET parameters are URL query strings, never a
        # JSON request body with numeric values (which the strict API rejects).
        target = params.empty? ? url : "#{url}?#{params.to_query}"
        client.get(target, headers: {"Accept" => "application/json"})
        check!(client.request.query_parameters == params.stringify_keys.transform_values(&:to_s),
          "HTTP receipt GET did not use exact query parameters")
      else
        client.public_send(verb, url, params: params, as: :json)
      end
      check!(client.response.status == status,
        "live receipt HTTP #{verb} expected #{status}, got #{client.response.status}")
      if private_response
        check!(client.response.headers["Cache-Control"] == "private, no-store" &&
          client.response.headers["X-Content-Type-Options"] == "nosniff",
          "live receipt HTTP response not private/no-store")
      end
      client.response
    end

    anonymous = session.call
    request.call(anonymous, :get, index, 401, {}, false)
    request.call(anonymous, :patch, acknowledge, 401, payload, false)
    peer = session.call(@peer)
    check!(request.call(peer, :get, index, 403).body.empty? &&
      request.call(peer, :patch, acknowledge, 403, payload).body.empty?,
      "peer HTTP response exposed owner receipt")
    owner = session.call(@owner)
    response = request.call(owner, :get, index, 200, {limit: 1})
    pending = expected_page.fetch(:entries).sole
    check!(JSON.parse(response.body) == json.call(expected_page),
      "HTTP receipt page differs from exact signed journal projection")
    empty_page = expected_page.merge(entries: [], next_event_id: event.id, more_events: false)
    check!(JSON.parse(request.call(owner, :get, index, 200,
      {after_event_id: event.id, limit: 1}).body) == json.call(empty_page),
      "HTTP receipt pagination duplicated the committed event")

    request.call(owner, :get, index, 422, {limit: 21})
    request.call(owner, :patch, acknowledge, 422, {receipt: {confirmed: false, expected_status: "pending"}})
    request.call(owner, :patch, acknowledge, 422, {receipt: {confirmed: true, expected_status: "pending", send: true}})
    request.call(owner, :patch,
      routes.acknowledge_room_ai_live_owner_receipt_path(room, event.id + 1), 422, payload)
    scope_key = AiWorkspace::DialoguePilotScope::ENV_KEY
    saved_scope = ENV[scope_key]
    begin
      ENV.delete(scope_key)
      request.call(owner, :get, index, 403)
      request.call(owner, :patch, acknowledge, 403, payload)
    ensure
      ENV[scope_key] = saved_scope
    end

    # A stored, shape-valid but incorrect signature must fail closed at the
    # route, not simply hide an entry, and must not acknowledge it.
    signature = event.live_reply_hmac
    begin
      invalid_signature = signature == "e" * 64 ? "f" * 64 : "e" * 64
      AiDialogueSimulationEvent.where(id: event.id).update_all(live_reply_hmac: invalid_signature)
      request.call(owner, :get, index, 422)
      request.call(owner, :patch, acknowledge, 422, payload)
    ensure
      AiDialogueSimulationEvent.where(id: event.id).update_all(live_reply_hmac: signature)
    end
    check!(receipt.reload.acknowledged_at.nil? &&
      JSON.parse(request.call(owner, :get, index, 200, {limit: 1}).body) == json.call(expected_page),
      "denied HTTP request changed the pending signed receipt")

    # A real PATCH persists awareness once; a fresh authenticated session
    # resolves a potentially lost response by GET only. No replay is needed
    # to recover; the duplicate PATCH below is a deliberate conflict probe.
    response = request.call(owner, :patch, acknowledge, 200, payload)
    persisted_at = receipt.reload.acknowledged_at
    check!(persisted_at.present?, "owner HTTP acknowledgement did not commit")
    acknowledged = pending.merge(receipt_status: :acknowledged,
      acknowledged_at: persisted_at.utc.iso8601(6))
    check!(JSON.parse(response.body) == json.call({entry: acknowledged}),
      "HTTP acknowledgement exposed unexpected data or changed attribution")
    fresh_owner = session.call(@owner)
    expected_read = expected_page.merge(entries: [acknowledged])
    check!(JSON.parse(request.call(fresh_owner, :get, index, 200, {limit: 1}).body) ==
      json.call(expected_read), "fresh HTTP session did not recover acknowledged receipt")
    check!(JSON.parse(request.call(fresh_owner, :patch, acknowledge, 409, payload).body) ==
      {"error" => "receipt_already_acknowledged"} &&
      receipt.reload.acknowledged_at == persisted_at, "duplicate HTTP acknowledgement changed receipt")
    puts "P1_LIVE_REPLY_DRILL AUTHENTICATED_HTTP_SIGNED_RECEIPT_SCOPE_ACK_RECOVERY PASS"
    acknowledged
  end

  def live_reply_child_run(mode, room_id, owner_id, proposal_id, decision_id)
    require "minitest/mock"
    room = Room.find(Integer(room_id, 10))
    owner = User.find(Integer(owner_id, 10))
    args = {actor: owner, room: room, proposal_id: Integer(proposal_id, 10),
      expected_decision_id: Integer(decision_id, 10)}
    output = IO.for_fd(3, "w")
    input = IO.for_fd(4, "r")
    output.sync = true
    pid = backend_pid
    report = ->(payload) { output.puts(JSON.generate(payload)) }
    report.call(phase: "live_reply_ready", backend_pid: pid)
    check!(input.gets&.strip == "run", "invalid reply command")
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      if mode == "live_reply_hold"
        # No runtime hook: in this isolated child, suspend only after the
        # real receipt INSERT, while the actual writer transaction is open.
        barrier = Module.new do
          define_method(:create!) do |**attributes|
            row = super(**attributes)
            report.call(phase: "live_reply_uncommitted", backend_pid: pid)
            raise "unexpected live reply release" unless input.gets&.strip == "commit"
            row
          end
        end
        AiDialogueOwnerReceipt.singleton_class.prepend(barrier)
      end
      service = AiWorkspace::DialogueSimulationJournal.new
      result = if mode == "live_reply_read"
        service.read_live_reply_commit!(**args)
      else
        service.commit_live_reply!(**args, confirmed: true)
      end
      check!(!result[:paid_authorized] && !result[:send_authorized] && !result[:retry_authorized],
        "reply result exposed new execution authority")
      report.call(phase: "live_reply_done", result: result)
    end
  ensure
    output&.close
    input&.close
  end

  def verify_live_operator_handoff!(result)
    handoff_id = result.fetch(:handoff_id)
    inbox = AiWorkspace::DialogueLiveOperatorHandoffInbox.new
    item = inbox.list!(actor: @owner, room: @room).find { |row| row.fetch(:id) == handoff_id }
    check!(item && item.fetch(:status) == "pending" &&
      item.fetch(:reason) == "missing_required_fact" &&
      !item.fetch(:paid_authorized) && !item.fetch(:send_authorized) &&
      !result.key?(:response_hmac) && !result.key?(:request_hmac),
      "durable handoff missing, unbounded or exposed provider evidence")

    effects_before = [Message.count, Notification.count, AiUsageReservation.count,
      AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count]
    # A direct close is legal without first marking seen. Prove the journal
    # record and the projection roll back together on an aborted transaction.
    AiDialogueSimulationEvent.transaction(requires_new: true) do
      closed = inbox.close!(actor: @owner, room: @room, handoff_id: handoff_id,
        expected_status: "pending", confirmed: true)
      check!(closed.fetch(:status) == "closed" && closed.fetch(:acknowledged_at).nil? &&
        closed.fetch(:closed_at).present?, "direct close invented acknowledgement")
      begin
        inbox.acknowledge!(actor: @owner, room: @room,
          handoff_id: handoff_id, expected_status: "pending")
        raise "closed handoff could still be acknowledged"
      rescue AiWorkspace::DialogueLiveOperatorHandoffInbox::Conflict
      end
      raise ActiveRecord::Rollback
    end
    check!(inbox.list!(actor: @owner, room: @room).find { |row| row.fetch(:id) == handoff_id } == item,
      "rolled-back closure escaped the transaction")
    acknowledged = inbox.acknowledge!(actor: @owner, room: @room,
      handoff_id: handoff_id, expected_status: "pending")
    check!(acknowledged.fetch(:status) == "acknowledged" &&
      !acknowledged.fetch(:paid_authorized) && !acknowledged.fetch(:send_authorized),
      "owner acknowledgement granted authority")

    begin
      inbox.acknowledge!(actor: @owner, room: @room,
        handoff_id: handoff_id, expected_status: "pending")
      raise "acknowledged handoff accepted a duplicate acknowledgement"
    rescue AiWorkspace::DialogueLiveOperatorHandoffInbox::Conflict
      # The locked pending-state compare-and-set prevents replay.
    end

    check!(AiDialogueLiveOperatorHandoff.find(handoff_id).status == "acknowledged" &&
      effects_before == [Message.count, Notification.count, AiUsageReservation.count,
        AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count],
      "operator acknowledgement created a message, notification, receipt, transport event or spend")
    puts "P1_OWNER_HANDOFF_DRILL DURABLE_ACK_NO_SEND_NO_SPEND PASS"
  end

  def verify_live_operator_handoff_closure!(source, newer, hold)
    handoff = AiDialogueLiveOperatorHandoff.find_by!(ai_usage_reservation_id: hold.id)
    inbox = AiWorkspace::DialogueLiveOperatorHandoffInbox.new
    args = {actor: @owner, room: @room, handoff_id: handoff.id, confirmed: true}
    original = hold.reload.attributes
    effects = [Message.count, Notification.count, AiUsageReservation.count,
      AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count]
    before_ack = handoff.acknowledged_at.utc.iso8601(6)
    check!(states(source.id).last == "generation_planned", "acknowledgement advanced FIFO")

    begin
      inbox.close!(**args, expected_status: "pending")
      raise "stale expected status closed an acknowledged handoff"
    rescue AiWorkspace::DialogueLiveOperatorHandoffInbox::Conflict
      # Exact CAS; owner must refresh.
    end
    begin
      inbox.close!(**args, expected_status: "acknowledged", confirmed: false)
      raise "unconfirmed closure accepted"
    rescue AiWorkspace::Errors::Unauthorized
    end

    begin
      inbox.close!(**args, actor: @peer, expected_status: "acknowledged")
      raise "customer closed an owner handoff"
    rescue AiWorkspace::Errors::Unauthorized
    end

    AiUsageReservation.transaction(requires_new: true) do
      hold.update_columns(live_response_input_tokens: 401)
      begin
        inbox.close!(**args, expected_status: "acknowledged")
        raise "corrupt settlement closed the FIFO"
      rescue AiWorkspace::Errors::InvalidSelection
      end
      check!(states(source.id).last == "generation_planned", "corrupt settlement advanced FIFO")
      raise ActiveRecord::Rollback
    end

    result = inbox.close!(**args, expected_status: "acknowledged")
    check!(result.fetch(:status) == "closed" && result.fetch(:acknowledged_at) == before_ack &&
      result.fetch(:closed_at).present? && !result.fetch(:paid_authorized) && !result.fetch(:send_authorized),
      "explicit close lost acknowledgement or granted authority")
    check!(states(source.id).last == "escalated" && states(newer.id) == %w[eligible queue_planned] &&
      handoff.reload.status == "acknowledged", "close did not terminalize only the selected run")
    terminal = AiDialogueSimulationEvent.find_by!(ai_dialogue_simulation_id: handoff.ai_dialogue_simulation_id,
      sequence: 6)
    check!(terminal.event == "escalate" && terminal.reason == "human_takeover", "wrong terminal record")

    begin
      inbox.close!(**args, expected_status: "acknowledged")
      raise "closed handoff replayed"
    rescue AiWorkspace::DialogueLiveOperatorHandoffInbox::Conflict
    end
    recovered = AiWorkspace::DialogueLiveOperatorHandoffInbox.new.list!(actor: @owner, room: @room)
      .find { |item| item.fetch(:id) == handoff.id }
    check!(recovered == result && hold.reload.attributes == original &&
      effects == [Message.count, Notification.count, AiUsageReservation.count,
        AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count],
      "closure recovery lost history or created a message, notification, receipt, transport or spend")
    puts "P1_OWNER_HANDOFF_DRILL EXPLICIT_CLOSE_EXACT_FIFO_NO_REPLAY_NO_SEND_NO_SPEND PASS"
  end

  def verify_faq_revisions!(wire)
    assets = AiWorkspace::KnowledgeAssets.new
    args = {room: @room, actor: @owner}
    receipt = AiDialoguePolicyRevision.find(wire.scope.fetch(:policy_id)).snapshot.configuration.knowledge_receipt
    match = lambda do |selection, question, request|
      @room.with_lock do
        AiWorkspace::DialogueLiveFaq.match!(**args, receipt: selection, question: question, request_hmac: request)
      end
    end
    request = wire.binding.fetch(:request_hmac)
    check!(match.call(receipt, @faq_question, request)&.hmac == wire.faq_hmac, "FAQ evidence changed")
    check!(match.call(receipt, @faq_question + " extra", request).nil?, "partial question matched")
    other_request = match.call(receipt, @faq_question, "0" * 64)
    check!(other_request.present? && other_request.hmac.present? &&
      other_request.hmac != wire.faq_hmac, "FAQ moved to other request")
    stale = lambda do |selection|
      begin
        match.call(selection, @faq_question, request)
        raise "stale FAQ accepted"
      rescue AiWorkspace::Errors::InvalidSelection
        # Previously reviewed selection must be unusable.
      end
    end
    entry = assets.edit!(**args, id: @faq_entry.id, expected_revision: @faq_entry.lock_version,
      text: "FAQ/1\nQ: #{@faq_question}\nA: Updated staging rule.")
    stale.call(receipt)
    entry = assets.share!(**args, id: entry.id, expected_revision: entry.lock_version, confirmed: true)
    stale.call(receipt)
    updated = assets.prepare!(**args, ids: [entry.id]).receipt
    revised = match.call(updated, @faq_question, request)
    check!(revised.present? && revised.hmac != wire.faq_hmac, "revised FAQ reused old proof")
    other = assets.create!(**args, text: "FAQ/1\nQ: #{@faq_question}\nA: Alternative rule.")
    assets.share!(**args, id: other.id, expected_revision: other.lock_version, confirmed: true)
    ambiguous = assets.prepare!(**args, ids: [entry.id, other.id]).receipt
    check!(match.call(ambiguous, @faq_question, request).nil?, "ambiguous FAQ resolved")
    assets.revoke!(**args, id: entry.id, expected_revision: entry.lock_version)
    stale.call(updated)
    peer_args = {room: @room, actor: @peer}
    peer_entry = assets.create!(**peer_args, text: "FAQ/1\nQ: #{@faq_question}\nA: Peer assertion.")
    assets.share!(**peer_args, id: peer_entry.id, expected_revision: peer_entry.lock_version, confirmed: true)
    peer_receipt = assets.prepare!(**args, ids: [peer_entry.id]).receipt
    check!(match.call(peer_receipt, @faq_question, request).nil?, "peer authored FAQ was trusted")
    puts "P1_FAQ_DRILL EXACT_REVISION_RESHARE_REVOKE PASS"
  end

  def with_live_fixture_adapter(wire, hold, stop: false, overage: false, retention: "enabled")
    expected = wire.metadata.fetch(:request_hmac)
    facts = wire.script.definition.fetch("facts").map do |id|
      {id: id, state: "unknown", value: nil, source_ref: nil}
    end
    text = JSON.generate(version: 1, proposed_action: @faq_entry ? "reply" : "handoff",
      risk_flags: @faq_entry ? [] : ["missing_required_fact"], facts: facts)
    response_body = JSON.generate(id: "synthetic-response-id", status: "completed",
      model: AiWorkspace::Providers::XaiResponses::MODEL,
      output: [{type: "message", role: "assistant", content: [{type: "output_text", text: text}]}],
      usage: {input_tokens: 400, output_tokens: 80, cost_in_usd_ticks: overage ? hold.reserved_ticks + 1 : 7_000_000})
    calls = 0
    transport = lambda do |request|
      calls += 1
      row = AiUsageReservation.find(hold.id)
      check!(calls == 1 && !ActiveRecord::Base.connection.transaction_open? &&
        row.state == "uncertain" && row.live_dispatch_request_hmac == expected &&
        row.live_response_observed_at.nil? && request.body == wire.body && request.path == "/v1/responses",
        "wire changed or transport entered before committed marker")
      ENV[AiWorkspace::DialogueLiveDispatch::ENV_KEY] = "0" if stop
      Struct.new(:code, :body).new("200", response_body)
    end
    provider_class = AiWorkspace::Providers::XaiResponses
    adapter = provider_class.new(api_key: ENV.fetch("XAI_API_KEY"), transport: stop ? transport : nil)
    unless stop
      # Exercise native signing and persistence, with no connection or real key.
      adapter.define_singleton_method(:live_connection) { raise "network forbidden in drill" }
      adapter.define_singleton_method(:live_response_body) { |request| [transport.call(request).body, "a" * 64, retention] }
    end
    captured = nil
    original = adapter.method(:generate_live_dialogue_wire!)
    capture = ->(prepared) { captured = original.call(prepared) }
    admission = Object.new
    admission.define_singleton_method(:verify!) { |prepared:| prepared.metadata.fetch(:request_hmac) == expected }
    AiWorkspace::DialogueLiveDispatchAdmission.stub(:new, admission) do
      provider_class.stub(:new, adapter) do
        adapter.stub(:generate_live_dialogue_wire!, capture) do
          unless stop
            profile_check = lambda do |prepared, key|
              prepared.scope.fetch(:provider_profile_fingerprint) == wire.scope.fetch(:provider_profile_fingerprint) &&
                key == ENV.fetch("XAI_API_KEY")
            end
            provider_class.stub(:current_profile?, profile_check) { yield -> { calls }, -> { captured } }
          else
            yield -> { calls }, -> { captured }
          end
        end
      end
    end
  end

  def live_response_hold_child(room_id, owner_id, phase = "before_commit")
    require "minitest/mock"
    output = IO.for_fd(3, "w")
    input = IO.for_fd(4, "r")
    output.sync = true
    pid = backend_pid
    # Block the receipt writer on either side of COMMIT, before accounting.
    hook = phase == "after_commit" ? :after_update_commit : :after_update
    AiUsageReservation.public_send(hook) do
      if saved_change_to_live_response_receipt_hmac? && live_response_receipt_hmac.present?
        output.puts(JSON.generate(phase: (phase == "after_commit" ? "live_response_committed" : "live_response_uncommitted"), backend_pid: pid))
        raise "receipt crash barrier unexpectedly released" unless input.gets&.strip == "commit"
      end
    end
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      args = {actor: User.find(Integer(owner_id, 10)), room: Room.find(Integer(room_id, 10))}
      wire = AiWorkspace::DialogueEvidenceObservation.new.prepare_next_live_request!(**args)
      hold = AiUsageReservation.find(wire.metadata.fetch(:reservation_id))
      with_live_fixture_adapter(wire, hold) do
        AiWorkspace::DialogueLiveDispatch.new.run!(**args, confirmed: true,
          expected_request_hmac: wire.metadata.fetch(:request_hmac))
      end
      raise "receipt crash drill did not stop"
    end
  ensure
    output&.close
    input&.close
  end

  def live_response_read_child(hold_id)
    require "minitest/mock"
    output = IO.for_fd(3, "w")
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      row = AiUsageReservation.find(Integer(hold_id, 10))
      output.puts(JSON.generate(receipt_hmac: row.live_response_receipt_hmac,
        state: row.state, full_hold: row.allocated_ticks == row.reserved_ticks && row.actual_ticks.nil?,
        integrity_valid: AiWorkspace::DialoguePaidRequestBinding.live_response_observation_integrity_valid?(row)))
    end
  ensure
    output&.close
  end

  def live_claim_child_run(mode, room_id, owner_id)
    require "minitest/mock"
    room = Room.find(Integer(room_id, 10))
    owner = User.find(Integer(owner_id, 10))
    output = IO.for_fd(3, "w")
    input = IO.for_fd(4, "r")
    output.sync = true
    report = ->(payload) { output.puts(JSON.generate(payload)) }
    report.call(phase: "live_claim_ready", backend_pid: backend_pid)
    check!(input.gets&.strip == "run", "invalid live claim command")
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      claim = lambda do
        ledger = AiWorkspace::PostgresUsageLedger.new
        result = if mode.start_with?("live_intent_")
          ledger.record_live_pilot_dispatch_intent!(actor: owner, room: room, confirmed: true)
        else
          ledger.claim_next_pilot_attempt!(actor: owner, room: room)
        end
        check!(!result[:paid_authorized] && !result[:send_authorized] && !result[:provider_called], "live claim granted dispatch")
        result.fetch(:status)
      rescue AiWorkspace::Errors::BudgetExceeded
        "blocked"
      end
      if %w[live_claim_hold live_intent_hold].include?(mode)
        ActiveRecord::Base.transaction do
          report.call(phase: "live_claim_uncommitted", status: claim.call)
          check!(input.gets&.strip == "commit", "unexpected live claim release")
        end
      else
        report.call(phase: "live_claim_done", status: claim.call)
      end
    end
  ensure
    output&.close
    input&.close
  end

  # Isolated real PostgreSQL process proof of the test-only dispatch
  # marker. No provider request or authorization is possible here.
  def run_product_dispatch_intent_lifecycle
    check!(ENV[SCOPE_KEY].nil? && Message.count.zero? && AiDialogueSimulation.count.zero? &&
      AiUsageReservation.count.zero?, "not an empty product dispatch database")
    ActiveRecord::Base.uncached do
      grant = seed_product_scope!("product-dispatch-intent")
      product_activate!(grant)
      source = source!("The redacted staging POST /orders returns HTTP 422 for zero quantity; no estimate or production change is approved.")
      settle_debounce!
      check!(run_product_worker!.size == 2 && states(source.id) == %w[eligible queue_planned context_planned policy_checked],
        "dispatch intent source not checked")
      args = {actor: @owner, room: @room}
      ledger = AiWorkspace::PostgresUsageLedger.new
      initial = AiWorkspace::DialogueProductAttemptReadiness.new.observe_next!(**args)
      receipt = ledger.reserve_product_test_attempt!(**args, observation: initial, confirmed: true)
      observer = AiWorkspace::DialogueProductClaimObservation.new
      observed = observer.observe_next!(**args)
      check!(observed.status == :claim_observed, "missing product claim")
      row = AiUsageReservation.find(receipt.fetch(:reservation_id))
      baseline = product_claim_effects
      identity = product_dispatch_identity(row)

      # Keep the same exact evidence while independently killing an
      # intent writer after UPDATE but before its outer transaction commits.
      crashed = product_intent_contender!("product_intent_hold")
      command(crashed, "run")
      frame = receive(crashed)
      check!(frame.fetch("phase") == "product_intent_uncommitted" &&
        frame.fetch("status") == "product_test_intent_recorded" &&
        row.reload.state == "reserved" && row.product_test_dispatch_intent_at.nil?,
        "uncommitted intent was visible or absent")
      terminate(crashed)
      check!(row.reload.state == "reserved" && row.product_test_dispatch_intent_at.nil? &&
        row.uncertain_at.nil? && product_dispatch_identity(row) == identity &&
        observer.observe_next!(**args) == observed && product_claim_effects == baseline,
        "precommit crash did not restore exact hold")
      puts "DIA3_PRODUCT_INTENT_DRILL PRECOMMIT_CRASH_ROLLBACK PASS"

      # Two children capture the same exact hold. Both actually wait on
      # our room row lock; neither may obtain the ledger lock first.
      contenders = Array.new(2) { product_intent_contender!("product_intent_commit_hold") }
      pids = contenders.map(&:claim_backend_pid)
      check!(pids.uniq.size == 2 && !pids.include?(backend_pid), "intent sessions not independent")
      Room.transaction do
        Room.lock.find(@room.id)
        contenders.each { |child| command(child, "run") }
        wait_for_locks!(pids)
        bind = ActiveRecord::Relation::QueryAttribute.new("ledger_key",
          AiWorkspace::PostgresUsageLedger::PG_LOCK_KEY, ActiveRecord::Type::Integer.new(limit: 8))
        check!(@db.select_value("SELECT pg_try_advisory_xact_lock($1)", "product intent lock order", [bind]) == true,
          "intent obtained ledger lock before room lock")
        check!(row.reload.state == "reserved" && row.product_test_dispatch_intent_at.nil?,
          "intent visible before room release")
      end
      frames = contenders.map { |child| receive(child) }
      check!(frames.all? { |f| f.fetch("phase") == "product_intent_committed" } &&
        frames.map { |f| f.fetch("status") }.sort == %w[blocked product_test_intent_recorded],
        "concurrent intent did not produce exactly one committed marker")
      row.reload
      check!(row.state == "uncertain" && row.product_test_dispatch_intent_at.present? &&
        row.product_test_dispatch_intent_at == row.uncertain_at &&
        row.allocated_ticks == row.reserved_ticks && row.actual_ticks.nil? && row.settled_at.nil? &&
        AiUsageReservation.count == 1 && product_dispatch_identity(row) == identity &&
        product_claim_effects == baseline, "incorrect committed uncertainty")
      marker = row.product_test_dispatch_intent_at
      puts "DIA3_PRODUCT_INTENT_DRILL CONCURRENT_EXACTLY_ONE PASS"

      # The winner is alive after COMMIT but before any subsequent work.
      # Kill it at that boundary, not before its transaction commits.
      contenders.zip(frames).each do |child, result|
        if result.fetch("status") == "product_test_intent_recorded"
          terminate(child)
        else
          command(child, "exit")
          finish(child)
        end
      end
      check!(row.reload.state == "uncertain" && row.product_test_dispatch_intent_at == marker &&
        row.allocated_ticks == row.reserved_ticks && row.actual_ticks.nil? &&
        product_claim_effects == baseline, "postcommit crash erased marker")
      puts "DIA3_PRODUCT_INTENT_DRILL POSTCOMMIT_CRASH_RETAINS_MARKER PASS"

      # A fresh interpreter observes the committed quarantine and may
      # neither re-enter claim nor dispatch. The original snapshot is
      # supplied only to test replay rejection, not as a credential.
      restarted = product_child("product_intent_restart")
      frame = receive(restarted)
      check!(frame.fetch("phase") == "product_intent_restart" &&
        frame.fetch("claim") == "blocked" && frame.fetch("readiness") == "blocked" &&
        frame.fetch("backend_pid") != backend_pid, "restart did not see quarantine")
      command(restarted, JSON.generate(observed.to_h))
      frame = receive(restarted)
      check!(frame.fetch("phase") == "product_intent_replay" && frame.fetch("status") == "blocked",
        "restart replay admitted")
      finish(restarted)
      forged = AiWorkspace::PostgresUsageLedger::Reservation.new(id: row.id,
        request_key_hash: row.request_key_hash, reserved_ticks: row.reserved_ticks, state: row.state)
      begin
        ledger.settle!(reservation: forged, cost_ticks: 0)
        raise "generic settlement accepted intent hold"
      rescue AiWorkspace::Errors::BudgetExceeded
        # Preserve the full uncertain allocation.
      end
      check!(AiUsageReservation.count == 1 && row.reload.state == "uncertain" &&
        row.product_test_dispatch_intent_at == marker && row.allocated_ticks == row.reserved_ticks &&
        row.actual_ticks.nil? && row.settled_at.nil? &&
        product_dispatch_identity(row) == identity && product_claim_effects == baseline,
        "restart/replay/settlement mutated committed marker")
      puts "DIA3_PRODUCT_INTENT_DRILL RESTART_DENIES_REPLAY PASS"
    end
    puts "DIA3_PRODUCT_INTENT_DRILL ALL PASS"
  ensure
    @children.each { |child| cleanup(child) }
    ENV.delete(SCOPE_KEY)
  end

  def product_dispatch_identity(row)
    row.attributes.slice("id", "user_id", "room_id", "dialogue_simulation_id", "purpose",
      "request_key_hash", "operation_fingerprint", "product_evidence_fingerprint", "reserved_ticks",
      "created_at", "day_utc", "month_utc")
  end

  def product_intent_contender!(mode)
    child = product_child(mode)
    frame = receive(child)
    check!(frame.fetch("phase") == "product_intent_ready" && frame.fetch("backend_pid") != backend_pid,
      "intent contender not ready")
    child.claim_backend_pid = frame.fetch("backend_pid")
    child
  end

  def product_claim_effects
    [Message.count, Notification.count, AiDialogueSimulation.count, AiDialogueSimulationEvent.count,
      AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count, AiEvidenceReviewEvent.count,
      AiDialoguePolicyRevision.count, AiDialogueConsentEvent.count, AiDialogueIntakeActivationEvent.count]
  end

  def live_claim_contender!(mode)
    child = product_child(mode)
    frame = receive(child)
    check!(frame.fetch("phase") == "live_claim_ready" && frame.fetch("backend_pid") != backend_pid,
      "live claim contender not ready")
    child.claim_backend_pid = frame.fetch("backend_pid")
    child
  end

  def product_claim_contender!(mode)
    child = product_child(mode)
    frame = receive(child)
    check!(frame.fetch("phase") == "product_claim_ready" && frame.fetch("backend_pid") != backend_pid,
      "product claim contender not ready")
    child.claim_backend_pid = frame.fetch("backend_pid")
    child
  end

  def finish_product_claim!(child)
    frame = receive(child)
    check!(frame.fetch("phase") == "product_claim_done", "product claim child did not finish")
    finish(child)
    frame
  end

  def checkpoint_child_run(mode, directory)
    root = File.realpath(ENV.fetch("RUNNER_TEMP"))
    check!(ENV[SCOPE_KEY].nil? && File.dirname(directory) == root &&
      File.basename(directory).start_with?("dia3-checkpoint-") &&
      File.realpath(directory) == directory, "invalid checkpoint drill directory")
    output = IO.for_fd(3, "w")
    input = IO.for_fd(4, "r")
    output.sync = true
    pid = backend_pid
    report = ->(payload) { output.puts(JSON.generate(payload)) }

    if mode == "checkpoint_hold"
      # Test-only process barrier around the real runner, never a runtime
      # hook. The wrapper holds its actual flock across this boundary.
      barrier = Module.new do
        define_method(:run!) do |**args|
          result = super(**args)
          report.call(phase: "before_checkpoint_replace", backend_pid: pid,
            cursor: result.next_cursor, progress: result.counts.fetch(:progress))
          raise "unexpected checkpoint hold release" unless input.gets&.strip == "continue"
          result
        end
      end
      AiWorkspace::DialogueProductRunner.prepend(barrier)
    end

    result = AiWorkspace::DialogueProductCheckpoint.new.run!(
      directory: directory, expected_database: "turbo_chat_dia3_process_drill", confirmed: true,
      max_pages: 1, page_limit: 1)
    report.call(phase: "checkpoint_done", backend_pid: pid, status: result.status,
      cursor: result.next_cursor, progress: result.counts.fetch(:progress), checked: result.counts.fetch(:checked))
  rescue AiWorkspace::DialogueProductCheckpoint::Busy
    report.call(phase: "checkpoint_done", backend_pid: pid, status: "busy")
  ensure
    output&.close
    input&.close
  end

  def child_run(mode)
    scope = AiWorkspace::DialogueOfflineScope.current || raise("scope disabled")
    @room = Room.find(scope.room_id)
    @owner = User.find(scope.actor_id)
    @peer = @room.participants.where.not(user_id: @owner.id).sole.user
    output = IO.for_fd(3, "w")
    input = IO.for_fd(4, "r")
    output.sync = true
    report = ->(payload) { output.puts(JSON.generate(payload)) }
    case mode
    when "source_hold"
      Message.transaction do
        source = source!("The zero-quantity staging POST /orders returns HTTP 422. No production fix is approved.")
        check!(states(source.id) == %w[eligible queue_planned], "source journal not atomic")
        report.call(phase: "source_ready", message_id: source.id, backend_pid: backend_pid)
        check!(input.gets&.strip == "commit", "source command invalid")
      end
      report.call(phase: "committed")
    when "worker_hold"
      Room.transaction do
        result = AiWorkspace::DialogueOfflineWorker.new.run_batch!(limit: 1)
        report.call(phase: "worker_ready", states: result.map(&:state).map(&:to_s))
        check!(input.gets&.strip == "commit", "worker command invalid")
      end
      report.call(phase: "committed")
    when "manual_reserve"
      report.call(phase: "contender_ready", backend_pid: backend_pid)
      check!(input.gets&.strip == "run", "manual command invalid")
      result = AiWorkspace::PostgresUsageLedger.new.reserve!(actor: @owner, room: @room,
        request_id: SecureRandom.uuid, purpose: "beautify")
      report.call(phase: "manual_done", reservation_id: result.id)
    when "claim_hold", "claim_one"
      report.call(phase: "contender_ready", backend_pid: backend_pid)
      run_id = Integer(input.gets.to_s.strip, 10)
      check!(run_id.positive?, "invalid run identity")
      if mode == "claim_hold"
        Room.transaction do
          result = claim!(run_id, scope.revision)
          report.call(phase: "claim_uncommitted", status: result.fetch(:status))
          check!(input.gets&.strip == "commit", "invalid claim command")
        end
        report.call(phase: "committed")
      else
        begin
          result = claim!(run_id, scope.revision)
          report.call(phase: "claim_done", status: result.fetch(:status))
        rescue AiWorkspace::Errors::BudgetExceeded
          report.call(phase: "claim_done", status: "blocked")
        end
      end
    when "receipt_hold", "receipt_record", "receipt_ack"
      report.call(phase: "contender_ready", backend_pid: backend_pid)
      event_key = input.gets.to_s.strip
      receipt_store = AiWorkspace::DialogueOwnerReceiptStore.new
      args = {actor: @owner, room: @room, event_key: event_key}
      if mode == "receipt_hold"
        Room.transaction do
          result = receipt_store.record!(**args)
          report.call(phase: "receipt_uncommitted", receipt_id: result.fetch(:receipt_id),
            status: result.fetch(:receipt_status))
          check!(input.gets&.strip == "commit", "receipt command invalid")
        end
        report.call(phase: "committed")
      else
        begin
          result = mode == "receipt_record" ? receipt_store.record!(**args) :
            receipt_store.acknowledge!(**args, confirmed: true)
          report.call(phase: "receipt_done", receipt_id: result.fetch(:receipt_id),
            status: result.fetch(:receipt_status), delivery: result.fetch(:delivery_status),
            acknowledged_at: result.fetch(:acknowledged_at)&.iso8601(6))
        rescue AiWorkspace::Errors::Unauthorized
          report.call(phase: "receipt_done", status: "blocked")
        end
      end
    when "worker_one", "worker_batch"
      report.call(phase: "contender_ready", backend_pid: backend_pid)
      check!(input.gets&.strip == "run", "worker command invalid")
      limit = mode == "worker_one" ? 1 : AiWorkspace::DialogueOfflineWorker::MAX_STEPS
      result = AiWorkspace::DialogueOfflineWorker.new.run_batch!(limit: limit)
      report.call(phase: "worker_done", states: result.map(&:state).map(&:to_s))
    else
      raise "unknown child mode"
    end
  ensure
    output&.close
    input&.close
  end

  # Product children intentionally have NO offline scope. Their identities
  # come only from the parent in this guarded disposable CI drill.
  def product_child_run(mode, room_id, owner_id)
    check!(ENV[SCOPE_KEY].nil?, "product proof must not depend on offline scope")
    @room = Room.find(Integer(room_id, 10))
    @owner = User.find(Integer(owner_id, 10))
    @peer = @room.participants.where.not(user_id: @owner.id).sole.user
    check!(@room.direct_message? && @room.accessible_to?(@owner), "invalid product drill room")
    check!(AiWorkspace::DialogueTransactionalEventProducer.product_schema_ready?,
      "product schema guard disabled on fully migrated drill database")
    output = IO.for_fd(3, "w")
    input = IO.for_fd(4, "r")
    output.sync = true
    report = ->(payload) { output.puts(JSON.generate(payload)) }
    if mode.start_with?("product_intent_")
      args = {actor: @owner, room: @room}
      observer = AiWorkspace::DialogueProductClaimObservation.new
      observation = observer.observe_next!(**args)
      ledger = AiWorkspace::PostgresUsageLedger.new
      if mode == "product_intent_restart"
        readiness = AiWorkspace::DialogueProductAttemptReadiness.new.observe_next!(**args)
        report.call(phase: "product_intent_restart", claim: observation.status,
          readiness: readiness.status, backend_pid: backend_pid)
        # Only the fixed test protocol uses JSON to transport an old
        # observation. Runtime API independently rederives authority.
        payload = JSON.parse(input.gets.to_s)
        check!(payload.fetch("status") == "claim_observed" &&
          payload.fetch("reason") == "dispatch_unproven", "invalid replay frame")
        payload["status"] = :claim_observed
        payload["reason"] = :dispatch_unproven
        replay = AiWorkspace::DialogueProductClaimObservation::Snapshot.new(**payload.transform_keys(&:to_sym)).freeze
        begin
          ledger.record_product_test_dispatch_intent!(**args, observation: replay, confirmed: true)
          raise "restart replay admitted"
        rescue AiWorkspace::Errors::InvalidSelection, AiWorkspace::Errors::BudgetExceeded,
            AiWorkspace::Errors::Unauthorized
          report.call(phase: "product_intent_replay", status: "blocked")
        end
      else
        check!(observation.status == :claim_observed, "intent observation unavailable")
        report.call(phase: "product_intent_ready", backend_pid: backend_pid)
        check!(input.gets&.strip == "run", "invalid product intent command")
        record = -> {
          result = ledger.record_product_test_dispatch_intent!(**args, observation: observation, confirmed: true)
          check!(!result.fetch(:provider_called) && !result.fetch(:paid_authorized) &&
            !result.fetch(:send_authorized), "intent granted authority")
          result.fetch(:status)
        }
        if mode == "product_intent_hold"
          ActiveRecord::Base.transaction do
            report.call(phase: "product_intent_uncommitted", status: record.call)
            check!(input.gets&.strip == "commit", "unexpected intent hold release")
          end
        else
          check!(mode == "product_intent_commit_hold", "invalid intent child mode")
          status = begin
            record.call
          rescue AiWorkspace::Errors::InvalidSelection, AiWorkspace::Errors::BudgetExceeded,
              AiWorkspace::Errors::Unauthorized
            "blocked"
          end
          # record has returned from the outermost transaction, so its
          # state is committed before this barrier is reported.
          report.call(phase: "product_intent_committed", status: status)
          check!(input.gets&.strip == "exit", "unexpected postcommit release")
        end
      end
    elsif mode.start_with?("product_claim_")
      args = {actor: @owner, room: @room}
      observation = AiWorkspace::DialogueProductAttemptReadiness.new.observe_next!(**args)
      if mode == "product_claim_restart"
        report.call(phase: "product_claim_restart", status: observation.status, backend_pid: backend_pid)
      else
        check!(observation.status == :candidate_observed, "product claim observation unavailable")
        report.call(phase: "product_claim_ready", backend_pid: backend_pid)
        check!(input.gets&.strip == "run", "invalid product claim command")
        claim = -> {
          receipt = AiWorkspace::PostgresUsageLedger.new.reserve_product_test_attempt!(
            **args, observation: observation, confirmed: true)
          check!(!receipt.fetch(:paid_authorized) && !receipt.fetch(:send_authorized), "claim granted authority")
          receipt.fetch(:status)
        }
        if mode == "product_claim_hold"
          ActiveRecord::Base.transaction do
            report.call(phase: "product_claim_uncommitted", status: claim.call)
            check!(input.gets&.strip == "commit", "unexpected product hold release")
          end
        else
          begin
            report.call(phase: "product_claim_done", status: claim.call)
          rescue AiWorkspace::Errors::InvalidSelection, AiWorkspace::Errors::BudgetExceeded,
              AiWorkspace::Errors::Unauthorized
            report.call(phase: "product_claim_done", status: "blocked")
          end
        end
      end
    elsif mode == "product_result_hold"
      ActiveRecord::Base.transaction do
        evidence = AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(actor: @owner, room: @room)
        result = record_product_result!(evidence)
        report.call(phase: "product_result_ready", step: result_step(result), backend_pid: backend_pid)
        check!(input.gets&.strip == "commit", "invalid result hold command")
      end
      report.call(phase: "committed")
    elsif mode.start_with?("product_result_")
      # Capture before reporting readiness, so competing writers both
      # carry the original exact checked observation into the write.
      evidence = if mode == "product_result_record"
        AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(actor: @owner, room: @room)
      end
      report.call(phase: "contender_ready", backend_pid: backend_pid)
      argument = input.gets.to_s.strip
      args = {actor: @owner, room: @room}
      journal = AiWorkspace::DialogueSimulationJournal.new
      begin
        case mode
        when "product_result_record"
          check!(argument == "run" && evidence, "invalid result record command")
          report.call(phase: "product_result_done", status: "ok", step: result_step(record_product_result!(evidence)))
        when "product_result_read"
          result = journal.read_product_result!(**args, id: Integer(argument, 10))
          check!(!result.fact_verified? && !result.paid_authorized? && !result.send_authorized?, "read granted authority")
          report.call(phase: "product_result_done", status: "ok", result: [result.id, result.state,
            result.sequence, result.policy_revision, result.source_message_id, result.step_id,
            result.fact_id, result.question, result.reason])
        when "product_result_discover"
          check!(argument == "run", "invalid discovery command")
          identity = journal.observe_pending_product_result!(**args)
          report.call(phase: "product_result_done", status: "ok", identity: identity && [identity.id, identity.policy_revision, identity.sequence])
        when "product_result_discard"
          result = journal.discard_product_result!(**args, id: Integer(argument, 10),
            expected_revision: 1, expected_sequence: 5, confirmed: true)
          report.call(phase: "product_result_done", status: "ok", step: result_step(result))
        when "product_result_retire"
          check!(argument == "run", "invalid retire command")
          result = journal.retire_next_stale_product_result!(**args)
          report.call(phase: "product_result_done", status: result ? "ok" : "empty", step: result && result_step(result))
        else
          raise "unknown product result mode"
        end
      rescue AiWorkspace::Errors::InvalidSelection
        report.call(phase: "product_result_done", status: "blocked")
      end
    elsif mode == "product_worker_hold"
      ActiveRecord::Base.transaction do
        steps = product_worker_steps(limit: 1)
        check!(steps.size == 1, "product worker did not advance")
        report.call(phase: "product_worker_ready", steps: steps, backend_pid: backend_pid)
        check!(input.gets&.strip == "commit", "invalid product worker command")
      end
      report.call(phase: "committed")
    elsif mode == "product_source_hold"
      Message.transaction do
        source = source!("The zero-quantity staging POST /orders returns HTTP 422; no production change is approved.")
        check!(AiDialogueSimulation.exists?(source_message_id: source.id), "product source journal missing")
        check!(states(source.id) == %w[eligible queue_planned], "product journal not atomic")
        report.call(phase: "product_source_ready", message_id: source.id, backend_pid: backend_pid)
        check!(input.gets&.strip == "commit", "invalid product source command")
      end
      report.call(phase: "committed")
    else
      report.call(phase: "contender_ready", backend_pid: backend_pid)
      case mode
      when "product_source_one"
        check!(input.gets&.strip == "run", "invalid product source command")
        source = source!("The redacted staging request reproduces HTTP 422; no estimate is approved.")
        report.call(phase: "product_source_done", message_id: source.id)
      when "product_worker_one", "product_worker_batch"
        check!(input.gets&.strip == "run", "invalid product worker command")
        steps = product_worker_steps(limit: mode == "product_worker_one" ? 1 : AiWorkspace::DialogueProductWorker::MAX_STEPS)
        report.call(phase: "product_worker_done", steps: steps)
      when "product_replay"
        run = AiDialogueSimulation.find(Integer(input.gets.to_s.strip, 10))
        begin
          result = AiWorkspace::DialogueSimulationJournal.new.accept_product_inbound!(
            actor: @owner, room: @room, source_message_id: run.source_message_id,
            expected_revision: 1, expected_activation_event_id: run.activation_event_id,
            expected_consent_event_id: run.consent_event_id, expected_source_version: run.source_version)
          report.call(phase: "product_replay_done", status: result.status, simulation_id: result.simulation.id)
        rescue AiWorkspace::Errors::InvalidSelection, AiWorkspace::Errors::Unauthorized, AiWorkspace::Errors::ConsentRequired
          report.call(phase: "product_replay_done", status: "blocked")
        end
      when "product_activate"
        grant = Integer(input.gets.to_s.strip, 10)
        event = product_activate!(grant)
        report.call(phase: "product_activation_done", activation_event_id: event)
      else
        raise "unknown product child mode"
      end
    end
  rescue StandardError => error
    # Synthetic drill only. Report the exception class and location, not
    # arbitrary database error text or record contents, before re-raising.
    warn "DIA3 product child #{mode}: #{error.class} at #{error.backtrace&.first}"
    raise
  ensure
    output&.close
    input&.close
  end

  private

  def check!(condition, reason)
    raise "DIA3 process drill: #{reason}" unless condition
  end

  def seed_scope!
    @owner = User.create!(email: "dia3-owner@example.test", password: "synthetic-password-123")
    @peer = User.create!(email: "dia3-peer@example.test", password: "synthetic-password-123")
    @room = Room.create_private_room([@owner, @peer], "private_#{[@owner.id, @peer.id].sort.join('_')}")
    [@owner, @peer].each do |user|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
    end
    AiConversationGoal.create!(room: @room, user: @owner, revision: 1, active: true,
      purpose: "Investigate staging order validation; no approved production change or estimate.")
    script = {"version" => 1, "entry" => "reproduction", "facts" => ["staging_reproduced"],
      "steps" => [
        {"id" => "reproduction", "kind" => "ask", "fact" => "staging_reproduced",
          "question" => "Does a zero-quantity POST /orders reproduce HTTP 422 in staging?",
          "next" => "decision"},
        {"id" => "decision", "kind" => "branch", "fact" => "staging_reproduced",
          "if_true" => "goal", "if_false" => "handoff"},
        {"id" => "goal", "kind" => "complete", "requires" => {"staging_reproduced" => true}},
        {"id" => "handoff", "kind" => "handoff", "reason" => "missing_required_fact"}
      ]}
    store = AiWorkspace::DialoguePolicyStore.new
    store.publish!(actor: @owner, room: @room, expected_revision: 0, mode: "suggest",
      confirmed: true, allowed_peer_ids: [@peer.id], max_spend_ticks: 1_000_000_000,
      max_turns: 2, max_duration_seconds: 300, goal_revision: 1, channel: "chat", script: script,
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC",
        windows: (1..7).map { |day| [day, 0, 1440] }))
    @grant = store.record_peer_consent!(actor: @peer, room: @room, owner_id: @owner.id,
      expected_revision: 1, expected_event_id: nil, granted: true, confirmed: true)
    ENV[SCOPE_KEY] = [@owner.id, @room.id, 1, @grant].join(":")
  end

  def prove_atomic_claim!
    store = AiWorkspace::DialoguePolicyStore.new
    previous = store.read(actor: @owner, room: @room)
    policy = store.publish!(actor: @owner, room: @room, expected_revision: previous.revision,
      mode: "auto_limited", confirmed: true, allowed_peer_ids: [@peer.id],
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      goal_revision: 1, channel: "chat", script: previous.configuration.script.definition,
      schedule: previous.configuration.schedule)
    grant = store.record_peer_consent!(actor: @peer, room: @room, owner_id: @owner.id,
      expected_revision: policy.revision, expected_event_id: nil, granted: true, confirmed: true)
    ENV[SCOPE_KEY] = [@owner.id, @room.id, policy.revision, grant].join(":")
    # A source editor that does not acquire the room lock must still
    # serialize with the claim's metadata row lock. Commit the edit while
    # the independent claimant waits and require a fresh denial.
    edited = source!("The zero-quantity staging request appears to return HTTP 422; no fix is approved.")
    settle_debounce!
    check!(run_worker == %w[context_planned policy_checked], "edit race source not ready")
    edited_run = AiDialogueSimulation.find_by!(source_message_id: edited.id)
    editor_race = nil
    Message.transaction do
      edited.update!(body: "The reproduction is withdrawn; investigate again before proposing an estimate.")
      editor_race = spawn_child("claim_one")
      frame = receive(editor_race)
      check!(frame.fetch("phase") == "contender_ready", "edit contender not ready")
      command(editor_race, edited_run.id)
      wait_for_locks!([frame.fetch("backend_pid")])
      check!(AiUsageReservation.count.zero?, "claim reserved before source commit")
    end
    frame = receive(editor_race)
    check!(frame.fetch("phase") == "claim_done" && frame.fetch("status") == "blocked",
      "edited source claim not blocked")
    finish(editor_race)
    check!(AiUsageReservation.count.zero?, "edited source left a hold")
    puts "DIA3_PROCESS_DRILL SOURCE_EDIT_CLAIM_RACE PASS"

    # Revoke the existing manual context grant in another transaction;
    # no claim may be persisted using the earlier dependency fingerprint.
    revoked = source!("Please review the redacted staging request; the estimate remains unapproved.")
    settle_debounce!
    check!(run_worker == %w[context_planned policy_checked], "consent race source not ready")
    revoked_run = AiDialogueSimulation.find_by!(source_message_id: revoked.id)
    consent_race = nil
    AiRoomContextConsent.transaction do
      AiRoomContextConsent.find_by!(room: @room, user: @peer).revoke!
      consent_race = spawn_child("claim_one")
      frame = receive(consent_race)
      check!(frame.fetch("phase") == "contender_ready", "consent contender not ready")
      command(consent_race, revoked_run.id)
      wait_for_locks!([frame.fetch("backend_pid")])
      check!(AiUsageReservation.count.zero?, "claim reserved before consent commit")
    end
    frame = receive(consent_race)
    check!(frame.fetch("phase") == "claim_done" && frame.fetch("status") == "blocked",
      "revoked context claim not blocked")
    finish(consent_race)
    check!(AiUsageReservation.count.zero?, "revoked context left a hold")
    puts "DIA3_PROCESS_DRILL CONTEXT_REVOKE_CLAIM_RACE PASS"

    # Restoring manual context never revives the invalidated policy.
    AiRoomContextConsent.find_by!(room: @room, user: @peer).grant!
    policy = store.publish!(actor: @owner, room: @room, expected_revision: policy.revision,
      mode: "auto_limited", confirmed: true, allowed_peer_ids: [@peer.id],
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      goal_revision: 1, channel: "chat", script: policy.configuration.script.definition,
      schedule: policy.configuration.schedule)
    grant = store.record_peer_consent!(actor: @peer, room: @room, owner_id: @owner.id,
      expected_revision: policy.revision, expected_event_id: nil, granted: true, confirmed: true)
    ENV[SCOPE_KEY] = [@owner.id, @room.id, policy.revision, grant].join(":")
    policy = prove_cancellation_race!(store, policy, explicit: false)
    policy = prove_cancellation_race!(store, policy, explicit: true)
    source = source!("The staging request is confirmed for investigation only; no estimate or production change is approved.")
    settle_debounce!
    check!(run_worker == %w[context_planned policy_checked], "claim source not ready")
    run = AiDialogueSimulation.find_by!(source_message_id: source.id)
    baseline = [Message.count, Notification.count, AiDialogueSimulationEvent.count]
    crashed = spawn_child("claim_hold")
    check!(receive(crashed).fetch("phase") == "contender_ready", "claim crash process not ready")
    command(crashed, run.id)
    frame = receive(crashed)
    check!(frame.fetch("phase") == "claim_uncommitted" && frame.fetch("status") == "synthetic_reserved",
      "claim did not reach uncommitted hold")
    check!(AiUsageReservation.count.zero?, "uncommitted hold visible")
    terminate(crashed)
    check!(AiUsageReservation.count.zero?, "crashed claim survived")
    puts "DIA3_PROCESS_DRILL CLAIM_CRASH_ROLLBACK PASS"

    contenders = []
    manual = nil
    Room.transaction do
      Room.lock.find(@room.id)
      contenders = [spawn_child("claim_one"), spawn_child("claim_one")]
      manual = spawn_child("manual_reserve")
      frames = (contenders + [manual]).map { |child| receive(child) }
      check!(frames.all? { |f| f.fetch("phase") == "contender_ready" }, "claim contenders not ready")
      pids = frames.map { |f| f.fetch("backend_pid") }
      check!(pids.uniq.size == 3 && !pids.include?(backend_pid), "claim sessions not independent")
      contenders.each { |child| command(child, run.id) }
      command(manual, "run")
      wait_for_locks!(pids)
      # With the old inversion the manual process would hold the ledger
      # advisory lock while blocked by our room FK/row lock.
      bind = ActiveRecord::Relation::QueryAttribute.new("ledger_key",
        AiWorkspace::PostgresUsageLedger::PG_LOCK_KEY, ActiveRecord::Type::Integer.new(limit: 8))
      check!(@db.select_value("SELECT pg_try_advisory_xact_lock($1)", "ledger lock order proof", [bind]) == true,
        "ledger acquired before room lock")
    end
    results = contenders.map do |child|
      frame = receive(child)
      check!(frame.fetch("phase") == "claim_done", "claim contender did not finish")
      finish(child)
      frame.fetch("status")
    end
    check!(results.sort == %w[blocked synthetic_reserved], "duplicate claim or no winner")
    manual_frame = receive(manual)
    check!(manual_frame.fetch("phase") == "manual_done", "manual reservation did not finish")
    finish(manual)
    manual_row = AiUsageReservation.find(manual_frame.fetch("reservation_id"))
    check!(manual_row.purpose == "beautify" && manual_row.dialogue_simulation_id.nil? &&
      manual_row.state == "reserved", "manual attribution changed")
    row = AiUsageReservation.find_by!(dialogue_simulation_id: run.id)
    check!(AiUsageReservation.count == 2 && row.state == "reserved" && row.actual_ticks.nil? &&
      row.allocated_ticks == AiWorkspace::PostgresUsageLedger::REQUEST_TICKS, "incorrect canonical hold")
    check!([Message.count, Notification.count, AiDialogueSimulationEvent.count] == baseline,
      "accounting affected source or journal")
    puts "DIA3_PROCESS_DRILL CLAIM_CONCURRENT_SINGLE_HOLD PASS"
    puts "DIA3_PROCESS_DRILL MIXED_LEDGER_LOCK_ORDER PASS"
  end

  def prove_owner_receipts!
    # Historical mode and stop events are still recorded audit, not Send
    # authorization. Use the canonical projection, not fabricated sources.
    page = AiWorkspace::DialogueOwnerEventHistory.new.read(actor: @owner, room: @room)
    policy_key = page.mode_changes.first.fetch(:event_key)
    stop_key = page.simulation_events.first.fetch(:event_key)
    other_key = page.mode_changes.last.fetch(:event_key)
    check!(policy_key != other_key && AiDialogueOwnerReceipt.count.zero?, "receipt setup invalid")
    store = AiWorkspace::DialogueOwnerReceiptStore.new
    args = {actor: @owner, room: @room}
    baseline = effects + [AiDialoguePolicyRevision.count, AiDialogueSimulationEvent.count, AiDialogueConsentEvent.count]
    ledger = AiUsageReservation.order(:id).pluck(:id, :state, :allocated_ticks, :actual_ticks)
    # A crash after materialization but before COMMIT must leave no receipt.
    crashed = spawn_child("receipt_hold")
    check!(receive(crashed).fetch("phase") == "contender_ready", "receipt crash contender not ready")
    command(crashed, policy_key)
    frame = receive(crashed)
    check!(frame.fetch("phase") == "receipt_uncommitted" && frame.fetch("status") == "pending",
      "receipt did not reach uncommitted state")
    check!(!AiDialogueOwnerReceipt.exists?(frame.fetch("receipt_id")), "uncommitted receipt visible")
    terminate(crashed)
    check!(AiDialogueOwnerReceipt.count.zero?, "crashed receipt survived")
    puts "DIA3_PROCESS_DRILL OWNER_RECEIPT_CRASH_ROLLBACK PASS"

    # Both independent workers demonstrably wait on the same room lock.
    # Replay one source twice concurrently; then acknowledge it twice.
    frames = receipt_contenders!("receipt_record", policy_key)
    check!(frames.all? { |f| f.fetch("status") == "pending" && f.fetch("delivery") == "not_attempted" } &&
      frames.map { |f| f.fetch("receipt_id") }.uniq.size == 1 && AiDialogueOwnerReceipt.count == 1,
      "duplicate receipt or false delivery")
    id = frames.first.fetch("receipt_id")
    frames = receipt_contenders!("receipt_ack", policy_key)
    check!(frames.all? { |f| f.fetch("status") == "acknowledged" && f.fetch("delivery") == "not_attempted" &&
      f.fetch("receipt_id") == id && f.fetch("acknowledged_at").present? } &&
      frames.map { |f| f.fetch("acknowledged_at") }.uniq.size == 1 &&
      AiDialogueOwnerReceipt.count == 1, "duplicate or changed acknowledgement")
    check!(AiDialogueOwnerReceipt.find(id).acknowledged_at.utc.iso8601(6) == frames.first.fetch("acknowledged_at"),
      "acknowledgement not durable")
    puts "DIA3_PROCESS_DRILL OWNER_RECEIPT_CONCURRENT_RECORD_ACK PASS"

    stop = store.record!(**args, event_key: stop_key)
    check!(stop.fetch(:receipt_status) == :pending && AiDialogueOwnerReceipt.count == 2,
      "stop receipt not pending")
    contenders = []
    # Delete the membership without acquiring the room lock; both receipt
    # paths must check the actual current membership row after waiting.
    Participant.transaction do
      @room.participants.find_by!(user: @owner).destroy!
      contenders = [spawn_child("receipt_record"), spawn_child("receipt_ack")]
      ready = contenders.map { |child| receive(child) }
      pids = ready.map { |f| f.fetch("backend_pid") }
      check!(ready.all? { |f| f.fetch("phase") == "contender_ready" } &&
        pids.uniq.size == 2 && !pids.include?(backend_pid), "receipt revoke sessions not independent")
      command(contenders.first, other_key)
      command(contenders.last, stop_key)
      wait_for_locks!(pids)
    end
    contenders.each do |child|
      result = receive(child)
      check!(result.fetch("phase") == "receipt_done" && result.fetch("status") == "blocked",
        "removed membership allowed receipt mutation")
      finish(child)
    end
    check!(AiDialogueOwnerReceipt.count == 2 &&
      AiDialogueOwnerReceipt.find(stop.fetch(:receipt_id)).acknowledged_at.nil? &&
      effects + [AiDialoguePolicyRevision.count, AiDialogueSimulationEvent.count, AiDialogueConsentEvent.count] == baseline &&
      AiUsageReservation.order(:id).pluck(:id, :state, :allocated_ticks, :actual_ticks) == ledger,
      "receipt changed audit, messages, notification or ledger")
    puts "DIA3_PROCESS_DRILL OWNER_RECEIPT_MEMBERSHIP_REVOKE_RACE PASS"
  end

  def receipt_contenders!(mode, event_key)
    contenders = []
    Room.transaction do
      Room.lock.find(@room.id)
      contenders = [spawn_child(mode), spawn_child(mode)]
      ready = contenders.map { |child| receive(child) }
      pids = ready.map { |f| f.fetch("backend_pid") }
      check!(ready.all? { |f| f.fetch("phase") == "contender_ready" } &&
        pids.uniq.size == 2 && !pids.include?(backend_pid), "receipt sessions not independent")
      contenders.each { |child| command(child, event_key) }
      wait_for_locks!(pids)
    end
    contenders.map do |child|
      frame = receive(child)
      check!(frame.fetch("phase") == "receipt_done", "receipt contender did not finish")
      finish(child)
      frame
    end
  end

  def prove_cancellation_race!(store, policy, explicit:)
    # Exercise both cancellation entry points against independent
    # waiting sessions. No earlier holds: denial is not a quota artifact.
    target = source!("The staging request returns HTTP 422; the proposed estimate is not approved.")
    settle_debounce!
    check!(run_worker == %w[context_planned policy_checked], "cancellation source not ready")
    target_run = AiDialogueSimulation.find_by!(source_message_id: target.id)
    pending = source!("Please check the redacted request before proposing a fix.")
    settle_debounce!
    check!(AiUsageReservation.count.zero?, "cancellation race requires no earlier hold")
    claim = worker = nil
    message_count = Message.count
    event_count = AiDialogueSimulationEvent.count
    Room.transaction do
      if explicit
        result = AiWorkspace::DialogueOfflineControl.new.takeover!(actor: @owner, room: @room,
          id: target_run.id, expected_revision: policy.revision, expected_sequence: 4, confirmed: true)
        check!(result.run.state == :paused && result.run.stop_reason == "human_takeover", "takeover did not pause")
      else
        Message.create!(room: @room, user: @owner,
          body: "I am taking over the staging investigation manually. No estimate is approved.")
      end
      check!(store.read(actor: @owner, room: @room).off?, "cancellation did not publish OFF")
      claim = spawn_child("claim_one")
      worker = spawn_child("worker_one")
      frames = [claim, worker].map { |child| receive(child) }
      check!(frames.all? { |f| f.fetch("phase") == "contender_ready" }, "cancellation race not ready")
      pids = frames.map { |f| f.fetch("backend_pid") }
      check!(pids.uniq.size == 2 && !pids.include?(backend_pid), "cancellation sessions not independent")
      command(claim, target_run.id)
      command(worker, "run")
      wait_for_locks!(pids)
    end
    check!(receive(claim).fetch("status") == "blocked", "cancellation did not stop claim")
    finish(claim)
    check!(receive(worker).fetch("states").empty?, "cancellation did not stop worker")
    finish(worker)
    expected = %w[eligible queue_planned context_planned policy_checked]
    expected << "paused" if explicit
    check!(AiUsageReservation.count.zero? && states(pending.id) == %w[eligible queue_planned] &&
      states(target.id) == expected && Message.count == message_count + (explicit ? 0 : 1) &&
      AiDialogueSimulationEvent.count == event_count + (explicit ? 1 : 0),
      "cancellation revived old work or reserved")
    puts(explicit ? "DIA3_PROCESS_DRILL EXPLICIT_TAKEOVER_CLAIM_WORKER_RACE PASS" :
      "DIA3_PROCESS_DRILL HUMAN_OUTBOUND_CLAIM_WORKER_RACE PASS")

    resumed = store.publish!(actor: @owner, room: @room, expected_revision: policy.revision + 1,
      mode: "auto_limited", confirmed: true, allowed_peer_ids: [@peer.id],
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      goal_revision: 1, channel: "chat", script: policy.configuration.script.definition,
      schedule: policy.configuration.schedule)
    check!(run_worker.empty?, "old scope rearmed after new policy")
    grant = store.record_peer_consent!(actor: @peer, room: @room, owner_id: @owner.id,
      expected_revision: resumed.revision, expected_event_id: nil, granted: true, confirmed: true)
    ENV[SCOPE_KEY] = [@owner.id, @room.id, resumed.revision, grant].join(":")
    check!(run_worker.empty?, "new grant rearmed historical queue")
    resumed
  end

  def seed_product_scope!(label)
    ENV.delete(SCOPE_KEY)
    @owner = User.create!(email: "dia3-#{label}-owner@example.test", password: "synthetic-password-123")
    @peer = User.create!(email: "dia3-#{label}-peer@example.test", password: "synthetic-password-123")
    @room = Room.create_private_room([@owner, @peer], "private_#{[@owner.id, @peer.id].sort.join('_')}")
    [@owner, @peer].each do |user|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
    end
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Collect redacted staging order validation evidence; no price, deadline or production fix is approved.")
    yield if block_given?
    store = AiWorkspace::DialoguePolicyStore.new
    selection = {expected_revision: 0, preset: "clarify_and_handoff_v1", locale: "en",
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC",
        windows: (1..7).map { |day| [day, 0, 1440] }),
      goal_source: "room_instructions", use_instruction: true}
    args = {actor: @owner, room: @room}
    review = store.review_product_preset!(**args, **selection)
    store.apply_product_preset!(**args, **selection, review_token: review.fetch(:review_token), confirmed: true)
    grant = product_grant!
    check!(product_activation.status == :not_armed, "product setup armed itself")
    grant
  end

  def prove_product_intake!
    grant = seed_product_scope!("product")
    ledger = AiUsageReservation.order(:id).pluck(:id, :state, :allocated_ticks, :actual_ticks)
    receipts = AiDialogueOwnerReceipt.count

    # Source wins the room lock before the first activation. The waiting
    # activation may not retroactively enroll the already-written source.
    activation_child = nil
    preactivation_source = nil
    Message.transaction do
      preactivation_source = source!("The initial staging report precedes owner activation; no price is approved.")
      activation_child = product_child("product_activate")
      ready = receive(activation_child)
      check!(ready.fetch("phase") == "contender_ready", "activation contender not ready")
      command(activation_child, grant)
      wait_for_product_lock!(ready.fetch("backend_pid"))
      check!(!AiDialogueSimulation.exists?(source_message_id: preactivation_source.id), "unarmed source captured")
    end
    frame = receive(activation_child)
    check!(frame.fetch("phase") == "product_activation_done", "activation failed")
    activation = frame.fetch("activation_event_id")
    finish(activation_child)
    check!(product_activation.activation_event_id == activation &&
      !AiDialogueSimulation.exists?(source_message_id: preactivation_source.id), "historical source enrolled")
    puts "DIA3_PROCESS_DRILL PRODUCT_SOURCE_BEFORE_ACTIVATION_RACE PASS"

    # Real source process dies after both journal transitions but before COMMIT.
    crashed = product_child("product_source_hold")
    frame = receive(crashed)
    check!(frame.fetch("phase") == "product_source_ready", "product crash barrier missing")
    hidden!(frame.fetch("message_id"))
    terminate(crashed)
    hidden!(frame.fetch("message_id"))
    puts "DIA3_PROCESS_DRILL PRODUCT_SOURCE_CRASH_ROLLBACK PASS"

    writer = product_child("product_source_hold")
    frame = receive(writer)
    check!(frame.fetch("phase") == "product_source_ready", "product commit barrier missing")
    first = frame.fetch("message_id")
    hidden!(first)
    command(writer, "commit")
    check!(receive(writer).fetch("phase") == "committed", "product source not committed")
    finish(writer)
    check_product_source!(first, activation, grant)
    puts "DIA3_PROCESS_DRILL PRODUCT_SOURCE_COMMIT_VISIBILITY PASS"

    # Pause commits while a genuinely independent source waits on our lock.
    pause = nil
    blocked = product_source_after_barrier! do
      pause = product_activate!(grant, previous: activation, enabled: false)
    end
    check_product_blocked_source!(blocked)
    check!(product_activation.status == :paused, "explicit pause not durable")
    puts "DIA3_PROCESS_DRILL PRODUCT_PAUSE_SOURCE_RACE PASS"

    # Activation wins the lock; a waiting source must pin the new event,
    # not the previous activation or the messages received while paused.
    resumed = nil
    fresh = product_source_after_barrier! do
      resumed = product_activate!(grant, previous: pause)
    end
    check_product_source!(fresh, resumed, grant)
    check_product_blocked_source!(blocked)
    puts "DIA3_PROCESS_DRILL PRODUCT_RESUME_SOURCE_RACE PASS"

    # Withdrawal wins before source INSERT. A new grant alone cannot
    # revive the old activation. Only explicit activation enables fresh work.
    withdrawn = nil
    blocked = product_source_after_barrier! do
      withdrawn = product_grant!(previous: grant, granted: false)
    end
    check_product_blocked_source!(blocked)
    check!(product_activation.status == :stale, "withdrawal did not invalidate activation")
    grant = product_grant!(previous: withdrawn)
    still_blocked = source!("The staging validation remains under review; the new consent is not a quote.")
    check_product_blocked_source!(still_blocked.id)
    activation = product_activate!(grant, previous: resumed)
    puts "DIA3_PROCESS_DRILL PRODUCT_WITHDRAW_SOURCE_RACE PASS"

    # Real manual owner save wins before a waiting peer source. No stale
    # journal rewrite or auto-activation, and ordinary chat still commits.
    owner_reply = nil
    blocked = product_source_after_barrier! do
      owner_reply = Message.create!(room: @room, user: @owner,
        body: "I will handle the staging reproduction manually; no deployment or quote is approved.")
      check!(product_activation.status == :paused, "manual reply did not pause in transaction")
    end
    check_product_blocked_source!(blocked)
    check_product_blocked_source!(owner_reply.id)
    check!(product_activation.status == :paused, "manual takeover not durable")
    check!(AiUsageReservation.order(:id).pluck(:id, :state, :allocated_ticks, :actual_ticks) == ledger &&
      AiDialogueOwnerReceipt.count == receipts, "product intake changed ledger or owner receipt")
    check!(states(first) == %w[eligible queue_planned] && states(fresh) == %w[eligible queue_planned],
      "historical product journal changed")
    puts "DIA3_PROCESS_DRILL PRODUCT_MANUAL_TAKEOVER_SOURCE_RACE PASS"
  end

  def prove_product_dependency_intake!
    ledger = AiUsageReservation.order(:id).pluck(:id, :state, :allocated_ticks, :actual_ticks)
    receipts = AiDialogueOwnerReceipt.count

    # Existing context consent writers do not take the room lock. Prove
    # that the journal's shared consent-row locks and fresh observation
    # handle both outcomes of the competing real transaction.
    grant = seed_product_scope!("product-context")
    activation = product_activate!(grant)
    consent = AiRoomContextConsent.find_by!(room: @room, user: @peer)
    fresh = product_dependency_source!(rollback: true) do
      consent.reload.revoke!
    end
    check_product_source!(fresh, activation, grant)
    check!(consent.reload.enabled? && product_activation.status == :armed, "context rollback lost authority")
    puts "DIA3_PROCESS_DRILL PRODUCT_CONTEXT_REVOKE_ROLLBACK_SOURCE_RACE PASS"
    blocked = product_dependency_source! do
      consent.reload.revoke!
    end
    check_product_blocked_source!(blocked)
    check!(product_activation.status == :stale, "committed context revocation did not invalidate activation")
    check!(states(fresh) == %w[eligible queue_planned], "context revocation rewrote prior journal")
    puts "DIA3_PROCESS_DRILL PRODUCT_CONTEXT_REVOKE_COMMIT_SOURCE_RACE PASS"

    # No personal setting row exists initially. The writer serializes
    # through the User row, which the intake must lock even in this case.
    grant = seed_product_scope!("product-personal")
    activation = product_activate!(grant)
    check!(!AiPersonalEnablement.exists?(user_id: @owner.id), "personal race must start without preference row")
    fresh = product_dependency_source!(rollback: true) do
      AiWorkspace::PersonalEnablement.write(actor: @owner, enabled: false, expected_revision: 0)
    end
    check_product_source!(fresh, activation, grant)
    check!(!AiPersonalEnablement.exists?(user_id: @owner.id) && product_activation.status == :armed,
      "personal rollback lost authority")
    puts "DIA3_PROCESS_DRILL PRODUCT_PERSONAL_DISABLE_ROLLBACK_SOURCE_RACE PASS"
    blocked = product_dependency_source! do
      AiWorkspace::PersonalEnablement.write(actor: @owner, enabled: false, expected_revision: 0)
    end
    check_product_blocked_source!(blocked)
    check!(product_activation.status == :stale && !AiWorkspace::PersonalEnablement.read(actor: @owner).enabled,
      "personal disable did not invalidate activation")
    check!(states(fresh) == %w[eligible queue_planned], "personal disable rewrote prior journal")
    puts "DIA3_PROCESS_DRILL PRODUCT_PERSONAL_DISABLE_COMMIT_SOURCE_RACE PASS"

    check!(AiUsageReservation.order(:id).pluck(:id, :state, :allocated_ticks, :actual_ticks) == ledger &&
      AiDialogueOwnerReceipt.count == receipts, "product dependency races changed ledger or receipt")
  end

  def prove_product_remaining_dependencies!
    ledger = AiUsageReservation.order(:id).pluck(:id, :state, :allocated_ticks, :actual_ticks)
    receipts = AiDialogueOwnerReceipt.count

    # Replace the exact owner membership with another row for the same
    # account. No explicit parent room lock: exercise actual FK/row locks.
    grant = seed_product_scope!("product-membership")
    activation = product_activate!(grant)
    old_member = @room.participants.find_by!(user: @owner).id
    replace = -> do
      @room.participants.find_by!(user: @owner).destroy!
      Participant.create!(room: @room, user: @owner)
    end
    fresh = product_dependency_source!(rollback: true, &replace)
    check_product_source!(fresh, activation, grant)
    check!(@room.participants.find_by!(user: @owner).id == old_member && product_activation.status == :armed,
      "membership rollback lost authority")
    puts "DIA3_PROCESS_DRILL PRODUCT_MEMBERSHIP_REPLACE_ROLLBACK_SOURCE_RACE PASS"
    blocked = product_dependency_source!(&replace)
    check_product_blocked_source!(blocked)
    check!(@room.participants.find_by!(user: @owner).id != old_member && product_activation.status == :stale,
      "replacement membership inherited old authority")
    check!(states(fresh) == %w[eligible queue_planned], "membership replacement rewrote history")
    puts "DIA3_PROCESS_DRILL PRODUCT_MEMBERSHIP_REPLACE_COMMIT_SOURCE_RACE PASS"

    # A newly appended instruction is a phantom relative to the old
    # revision row. Deliberately use the model writer without Room.lock:
    # PostgreSQL's FK to Room must serialize its INSERT with intake.
    grant = seed_product_scope!("product-instruction")
    activation = product_activate!(grant)
    append_instruction = -> do
      RoomAiInstructionRevision.create!(room: @room, editor: @peer, revision_number: 2,
        content: "Recheck the redacted staging request before suggesting a fix; no price or deployment is approved.")
    end
    fresh = product_dependency_source!(rollback: true, &append_instruction)
    check_product_source!(fresh, activation, grant)
    check!(@room.ai_instruction_revisions.maximum(:revision_number) == 1 && product_activation.status == :armed,
      "instruction rollback lost authority")
    puts "DIA3_PROCESS_DRILL PRODUCT_INSTRUCTION_APPEND_ROLLBACK_SOURCE_RACE PASS"
    blocked = product_dependency_source!(&append_instruction)
    check_product_blocked_source!(blocked)
    check!(@room.ai_instruction_revisions.maximum(:revision_number) == 2 && product_activation.status == :stale,
      "new instruction inherited old authority")
    check!(states(fresh) == %w[eligible queue_planned], "instruction append rewrote history")
    puts "DIA3_PROCESS_DRILL PRODUCT_INSTRUCTION_APPEND_COMMIT_SOURCE_RACE PASS"

    # Knowledge uses the real service writer, which already locks Room.
    # Bind a reviewed exact asset before publication; new shares must not
    # silently expand that receipt. Edit/revoke of selected evidence denies.
    assets = AiWorkspace::KnowledgeAssets.new
    selected = nil
    grant = seed_product_scope!("product-knowledge") do
      selected = assets.create!(room: @room, actor: @peer,
        text: "Staging POST /orders with quantity zero returns HTTP 422. Production behavior is not verified.")
      selected = assets.share!(room: @room, actor: @peer, id: selected.id,
        expected_revision: selected.lock_version, confirmed: true)
    end
    activation = product_activate!(grant)
    policy_row = AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: 1)
    receipt = policy_row.snapshot.configuration.knowledge_receipt
    check!(receipt.fetch("ids") == [selected.id], "reviewed knowledge receipt not exact")
    fresh = product_dependency_source! do
      other = assets.create!(room: @room, actor: @peer,
        text: "The staging reproduction does not establish an approved implementation estimate.")
      assets.share!(room: @room, actor: @peer, id: other.id,
        expected_revision: other.lock_version, confirmed: true)
    end
    check_product_source!(fresh, activation, grant)
    check!(policy_row.reload.snapshot.configuration.knowledge_receipt == receipt &&
      assets.revalidate!(room: @room, actor: @owner, receipt: receipt).rows.map(&:id) == [selected.id],
      "new share expanded reviewed receipt")
    puts "DIA3_PROCESS_DRILL PRODUCT_KNOWLEDGE_NEW_SHARE_NOT_INCLUDED_RACE PASS"

    revoke = -> do
      assets.revoke!(room: @room, actor: @peer, id: selected.id,
        expected_revision: selected.reload.lock_version)
    end
    restored = product_dependency_source!(rollback: true, &revoke)
    check_product_source!(restored, activation, grant)
    check!(product_activation.status == :armed, "knowledge revoke rollback lost authority")
    puts "DIA3_PROCESS_DRILL PRODUCT_KNOWLEDGE_REVOKE_ROLLBACK_SOURCE_RACE PASS"
    edit = -> do
      assets.edit!(room: @room, actor: @peer, id: selected.id,
        expected_revision: selected.reload.lock_version,
        text: "Correction: only the redacted staging request is confirmed; further evidence is required.")
    end
    restored = product_dependency_source!(rollback: true, &edit)
    check_product_source!(restored, activation, grant)
    check!(product_activation.status == :armed, "knowledge edit rollback lost authority")
    puts "DIA3_PROCESS_DRILL PRODUCT_KNOWLEDGE_EDIT_ROLLBACK_SOURCE_RACE PASS"
    blocked = product_dependency_source!(&edit)
    check_product_blocked_source!(blocked)
    check!(selected.reload.shared_membership_id.nil? && product_activation.status == :stale,
      "edited selected knowledge retained old share authority")
    check!(states(fresh) == %w[eligible queue_planned] && states(restored) == %w[eligible queue_planned],
      "knowledge edit rewrote history")
    puts "DIA3_PROCESS_DRILL PRODUCT_KNOWLEDGE_EDIT_COMMIT_SOURCE_RACE PASS"

    grant = seed_product_scope!("product-knowledge-revoke") do
      selected = assets.create!(room: @room, actor: @peer,
        text: "The zero-quantity order reproduction is confirmed only in staging; no estimate is approved.")
      selected = assets.share!(room: @room, actor: @peer, id: selected.id,
        expected_revision: selected.lock_version, confirmed: true)
    end
    activation = product_activate!(grant)
    blocked = product_dependency_source!(&revoke)
    check_product_blocked_source!(blocked)
    check!(selected.reload.shared_membership_id.nil? && product_activation.status == :stale,
      "revoked selected knowledge retained authority")
    puts "DIA3_PROCESS_DRILL PRODUCT_KNOWLEDGE_REVOKE_COMMIT_SOURCE_RACE PASS"

    # Exercise existing journal acceptance directly with the immutable
    # original version: a competing source edit/delete is not a new inbound.
    grant = seed_product_scope!("product-source-version")
    activation = product_activate!(grant)
    edited = source!("The zero-quantity staging POST /orders returns HTTP 422; no price is approved.")
    deleted = source!("Please review the redacted staging request; no production change is approved.")
    [edited, deleted].each { |source| check_product_source!(source.id, activation, grant) }
    edit_run = AiDialogueSimulation.find_by!(source_message_id: edited.id)
    delete_run = AiDialogueSimulation.find_by!(source_message_id: deleted.id)
    edit_source = -> do
      Message.find(edited.id).update!(body: "Correction: the earlier reproduction was withdrawn; investigate before estimating.")
    end
    delete_source = -> { Message.find(deleted.id).destroy! }
    replay_counts = [AiDialogueSimulation.count, AiDialogueSimulationEvent.count]
    product_replay_after_writer!(edit_run, rollback: true, &edit_source)
    check_product_source!(edited.id, activation, grant)
    puts "DIA3_PROCESS_DRILL PRODUCT_SOURCE_EDIT_ROLLBACK_REPLAY_RACE PASS"
    product_replay_after_writer!(edit_run, &edit_source)
    check!(Message.find(edited.id).updated_at.utc.iso8601(6) != edit_run.source_version,
      "source edit did not change version")
    puts "DIA3_PROCESS_DRILL PRODUCT_SOURCE_EDIT_COMMIT_REPLAY_RACE PASS"
    product_replay_after_writer!(delete_run, rollback: true, &delete_source)
    check_product_source!(deleted.id, activation, grant)
    puts "DIA3_PROCESS_DRILL PRODUCT_SOURCE_DELETE_ROLLBACK_REPLAY_RACE PASS"
    product_replay_after_writer!(delete_run, &delete_source)
    check!(!Message.exists?(deleted.id) && !Notification.exists?(message_id: deleted.id), "source deletion not durable")
    check!([AiDialogueSimulation.count, AiDialogueSimulationEvent.count] == replay_counts &&
      states(edited.id) == %w[eligible queue_planned] && states(deleted.id) == %w[eligible queue_planned],
      "source edit/delete replay modified historical journal")
    puts "DIA3_PROCESS_DRILL PRODUCT_SOURCE_DELETE_COMMIT_REPLAY_RACE PASS"

    check!(AiUsageReservation.order(:id).pluck(:id, :state, :allocated_ticks, :actual_ticks) == ledger &&
      AiDialogueOwnerReceipt.count == receipts, "remaining product dependency proof changed ledger or receipt")
  end

  def prove_product_worker!
    grant = seed_product_scope!("product-worker")
    activation = product_activate!(grant)
    first = source!("The redacted staging POST /orders returns HTTP 422 for zero quantity; no price is approved.")
    second = source!("The same staging validation affects a second request; no production change is approved.")
    first_run = AiDialogueSimulation.find_by!(source_message_id: first.id)
    second_run = AiDialogueSimulation.find_by!(source_message_id: second.id)
    [first, second].each { |source| check_product_source!(source.id, activation, grant) }
    settle_debounce!
    baseline = product_worker_effects
    initial = %w[eligible queue_planned]
    planned = initial + %w[context_planned policy_checked]

    # A killed independent process cannot publish its uncommitted step.
    child = product_child("product_worker_hold")
    frame = receive(child)
    check!(frame.fetch("phase") == "product_worker_ready" &&
      frame.fetch("steps") == [[first_run.id, "context_planned", 3, nil]],
      "product worker crash barrier missing")
    check!(states(first.id) == initial, "uncommitted product transition visible")
    terminate(child)
    check!(states(first.id) == initial && product_worker_effects == baseline,
      "crashed product transition survived")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_CRASH_ROLLBACK PASS"

    # Competing backends acquire the shared room lock; exactly one advances
    # each sequence, and the second source cannot overtake the first.
    workers = []
    Room.transaction do
      Room.lock.find(@room.id)
      workers = Array.new(2) { product_child("product_worker_one") }
      frames = workers.map { |worker| receive(worker) }
      check!(frames.all? { |f| f.fetch("phase") == "contender_ready" }, "product workers not ready")
      pids = frames.map { |f| f.fetch("backend_pid") }
      check!(pids.uniq.size == 2 && !pids.include?(backend_pid), "product workers not independent")
      workers.each { |worker| command(worker, "run") }
      wait_for_locks!(pids)
    end
    steps = workers.flat_map { |worker| finish_product_worker!(worker) }
    check!(steps.sort_by { |step| step[2] } ==
      [[first_run.id, "context_planned", 3, nil], [first_run.id, "policy_checked", 4, nil]],
      "duplicate or non-FIFO product step")
    check!(states(first.id) == planned && states(second.id) == initial, "product FIFO violated")
    check!(run_product_worker! == [[second_run.id, "context_planned", 3, nil],
      [second_run.id, "policy_checked", 4, nil]] && run_product_worker!.empty?,
      "product worker restart did not drain exactly once")
    check!(states(second.id) == planned && product_worker_effects == baseline, "product worker changed other effects")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_CONCURRENT_FIFO_RESTART PASS"

    # Context writer does not acquire Room.lock. The worker must actually
    # block on the dependency row and rederive current authority.
    grant = seed_product_scope!("product-worker-context")
    activation = product_activate!(grant)
    source = source!("Please check the redacted staging reproduction before proposing a fix.")
    run = AiDialogueSimulation.find_by!(source_message_id: source.id)
    consent = AiRoomContextConsent.find_by!(room: @room, user: @peer)
    settle_debounce!
    baseline = product_worker_effects
    revoke = -> { consent.reload.revoke! }
    check!(product_worker_after_writer!(rollback: true, &revoke) ==
      [[run.id, "context_planned", 3, nil]], "context rollback did not preserve planning authority")
    check!(consent.reload.enabled? && product_activation.status == :armed, "context rollback not durable")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_CONTEXT_ROLLBACK_RACE PASS"
    check!(product_worker_after_writer!(&revoke) == [[run.id, "failed", 4, "permission_changed"]] &&
      run_product_worker!.empty? && product_worker_effects == baseline,
      "revoked context advanced or restarted worker")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_CONTEXT_COMMIT_RACE PASS"

    # Source version is immutable journal authority, not a request to
    # automatically adopt a later edit or a new activation.
    grant = seed_product_scope!("product-worker-source")
    activation = product_activate!(grant)
    source = source!("The staging POST /orders reproduces HTTP 422; no estimate is approved.")
    run = AiDialogueSimulation.find_by!(source_message_id: source.id)
    settle_debounce!
    edit = -> do
      Message.find(source.id).update!(body: "Correction: the staging reproduction needs further evidence; no estimate is approved.")
    end
    check!(product_worker_after_writer!(rollback: true, &edit) == [[run.id, "context_planned", 3, nil]],
      "source rollback did not preserve exact version")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_SOURCE_EDIT_ROLLBACK_RACE PASS"
    baseline = product_worker_effects
    check!(product_worker_after_writer!(&edit) == [[run.id, "failed", 4, "permission_changed"]] &&
      Message.find(source.id).updated_at.utc.iso8601(6) != run.source_version &&
      run_product_worker!.empty? && product_worker_effects == baseline,
      "edited source advanced or restarted worker")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_SOURCE_EDIT_COMMIT_RACE PASS"

    grant = seed_product_scope!("product-worker-delete")
    activation = product_activate!(grant)
    source = source!("Review the redacted staging validation before approving any implementation.")
    run = AiDialogueSimulation.find_by!(source_message_id: source.id)
    settle_debounce!
    delete = -> { Message.find(source.id).destroy! }
    check!(product_worker_after_writer!(rollback: true, &delete) == [[run.id, "context_planned", 3, nil]] &&
      Message.exists?(source.id), "source deletion rollback did not preserve planning authority")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_SOURCE_DELETE_ROLLBACK_RACE PASS"
    ledger = AiUsageReservation.count
    receipts = AiDialogueOwnerReceipt.count
    check!(product_worker_after_writer!(&delete) == [[run.id, "failed", 4, "permission_changed"]] &&
      !Message.exists?(source.id) && !Notification.exists?(message_id: source.id) &&
      run_product_worker!.empty? && AiUsageReservation.count == ledger && AiDialogueOwnerReceipt.count == receipts,
      "deleted source advanced or restarted worker")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_SOURCE_DELETE_COMMIT_RACE PASS"

    grant = seed_product_scope!("product-worker-activation")
    activation = product_activate!(grant)
    source = source!("The staging validation remains under review; no deployment is approved.")
    run = AiDialogueSimulation.find_by!(source_message_id: source.id)
    settle_debounce!
    baseline = product_worker_effects
    pause = nil
    check!(product_worker_after_writer!(rollback: true) {
      product_activate!(grant, previous: activation, enabled: false)
    } == [[run.id, "context_planned", 3, nil]], "pause rollback lost authority")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_PAUSE_ROLLBACK_RACE PASS"
    check!(product_worker_after_writer! {
      pause = product_activate!(grant, previous: activation, enabled: false)
    } == [[run.id, "failed", 4, "permission_changed"]], "paused activation advanced")
    resumed = product_activate!(grant, previous: pause)
    check!(resumed != activation && run_product_worker!.empty? && product_worker_effects == baseline,
      "new activation revived a stopped product run")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_PAUSE_COMMIT_REARM_RACE PASS"
  end

  def prove_product_worker_remaining_dependencies!
    grant = seed_product_scope!("product-worker-personal")
    activation = product_activate!(grant)
    check!(!AiPersonalEnablement.exists?(user_id: @owner.id), "personal race requires missing preference")
    product_worker_dependency_pair!("PERSONAL_DISABLE") do
      AiWorkspace::PersonalEnablement.write(actor: @owner, enabled: false, expected_revision: 0)
    end
    check!(!AiWorkspace::PersonalEnablement.read(actor: @owner).enabled &&
      product_activation.status == :stale, "personal disable not durable")

    grant = seed_product_scope!("product-worker-membership")
    activation = product_activate!(grant)
    old_member = @room.participants.find_by!(user: @owner).id
    product_worker_dependency_pair!("MEMBERSHIP_REPLACE") do
      @room.participants.find_by!(user: @owner).destroy!
      Participant.create!(room: @room, user: @owner)
    end
    check!(@room.participants.find_by!(user: @owner).id != old_member &&
      product_activation.status == :stale, "replacement membership retained authority")

    grant = seed_product_scope!("product-worker-instruction")
    activation = product_activate!(grant)
    product_worker_dependency_pair!("INSTRUCTION_APPEND") do
      RoomAiInstructionRevision.create!(room: @room, editor: @peer, revision_number: 2,
        content: "Verify the redacted staging order request before suggesting any fix; no price or deployment is approved.")
    end
    check!(@room.ai_instruction_revisions.maximum(:revision_number) == 2 &&
      product_activation.status == :stale, "appended instruction retained authority")

    assets = AiWorkspace::KnowledgeAssets.new
    selected = nil
    grant = seed_product_scope!("product-worker-knowledge") do
      selected = assets.create!(room: @room, actor: @peer,
        text: "The redacted zero-quantity staging request returns HTTP 422. Production behavior is not verified.")
      selected = assets.share!(room: @room, actor: @peer, id: selected.id,
        expected_revision: selected.lock_version, confirmed: true)
    end
    activation = product_activate!(grant)
    product_worker_dependency_pair!("KNOWLEDGE_REVOKE") do
      assets.revoke!(room: @room, actor: @peer, id: selected.id,
        expected_revision: selected.reload.lock_version)
    end
    check!(selected.reload.shared_membership_id.nil? &&
      product_activation.status == :stale, "revoked knowledge retained authority")

    grant = seed_product_scope!("product-worker-knowledge-edit") do
      selected = assets.create!(room: @room, actor: @peer,
        text: "The staging reproduction is confirmed only for the redacted request; no estimate is approved.")
      selected = assets.share!(room: @room, actor: @peer, id: selected.id,
        expected_revision: selected.lock_version, confirmed: true)
    end
    activation = product_activate!(grant)
    product_worker_dependency_pair!("KNOWLEDGE_EDIT") do
      assets.edit!(room: @room, actor: @peer, id: selected.id,
        expected_revision: selected.reload.lock_version,
        text: "Correction: further evidence is required before the staging result can support a fix.")
    end
    check!(selected.reload.shared_membership_id.nil? &&
      product_activation.status == :stale, "edited knowledge retained authority")

    grant = seed_product_scope!("product-worker-grant")
    activation = product_activate!(grant)
    withdrawn = nil
    product_worker_dependency_pair!("PEER_WITHDRAW") do
      withdrawn = product_grant!(previous: grant, granted: false)
    end
    check!(product_activation.status == :stale, "withdrawal retained authority")
    regrant = product_grant!(previous: withdrawn)
    check!(product_activation.status == :stale && run_product_worker!.empty?, "regrant revived old work")
    fresh_activation = product_activate!(regrant, previous: activation)
    check!(fresh_activation != activation && run_product_worker!.empty?, "new activation revived old work")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_PEER_REGRANT_NO_REVIVAL PASS"

    # Human takeover writes an ordinary message and its notification. That
    # is an intentional human effect, not a worker result or automatic Send.
    grant = seed_product_scope!("product-worker-takeover")
    activation = product_activate!(grant)
    source = source!("Please review the staging validation evidence; no implementation is approved.")
    run = AiDialogueSimulation.find_by!(source_message_id: source.id)
    settle_debounce!
    baseline = product_worker_effects
    reply = nil
    takeover = -> do
      reply = Message.create!(room: @room, user: @owner,
        body: "I will review the redacted staging reproduction manually; no deployment or quote is approved.")
      check!(product_activation.status == :paused, "manual reply did not pause inside transaction")
    end
    check!(product_worker_after_writer!(rollback: true, &takeover) == [[run.id, "context_planned", 3, nil]] &&
      !Message.exists?(reply.id) && !Notification.exists?(message_id: reply.id) &&
      product_activation.status == :armed && product_worker_effects == baseline,
      "manual takeover rollback lost authority or leaked ordinary chat")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_MANUAL_TAKEOVER_ROLLBACK_RACE PASS"
    check!(product_worker_after_writer!(&takeover) == [[run.id, "failed", 4, "permission_changed"]] &&
      product_activation.status == :paused && Message.exists?(reply.id) &&
      Notification.exists?(message_id: reply.id) &&
      !AiDialogueSimulation.exists?(source_message_id: reply.id) && run_product_worker!.empty?,
      "manual takeover commit did not stop the worker")
    after = product_worker_effects
    check!(after[0] == baseline[0] + 1 && after[1] == baseline[1] + 1 &&
      after.drop(2) == baseline.drop(2), "manual takeover produced non-human effects")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_MANUAL_TAKEOVER_COMMIT_RACE PASS"
  end

  # Both sides of a real writer transaction, not a stub or a preflight
  # observation. Fresh source per scope, same immutable run through stages.
  def product_worker_dependency_pair!(label)
    source = source!("The redacted staging POST /orders evidence needs review; no price or deployment is approved.")
    run = AiDialogueSimulation.find_by!(source_message_id: source.id)
    settle_debounce!
    baseline = product_worker_effects
    writer = -> { yield }
    check!(product_worker_after_writer!(rollback: true, &writer) == [[run.id, "context_planned", 3, nil]] &&
      product_activation.status == :armed && product_worker_effects == baseline,
      "dependency rollback did not preserve exact worker authority")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_#{label}_ROLLBACK_RACE PASS"
    check!(product_worker_after_writer!(&writer) == [[run.id, "failed", 4, "permission_changed"]] &&
      run_product_worker!.empty? &&
      states(source.id) == %w[eligible queue_planned context_planned failed] &&
      product_worker_effects == baseline, "dependency commit advanced or revived worker")
    puts "DIA3_PROCESS_DRILL PRODUCT_WORKER_#{label}_COMMIT_RACE PASS"
  end

  def record_product_result!(evidence)
    body = JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
      "facts" => [{"id" => "request_clarified", "state" => "unknown", "value" => nil, "source_ref" => nil}])
    AiWorkspace::DialogueSimulationJournal.new.record_next_product_result!(actor: @owner, room: @room,
      evidence: evidence, body: body, confirmed: true)
  end

  def result_step(result)
    [result.id, result.state.to_s, result.sequence, result.stop_reason]
  end

  def product_result_effects
    product_worker_effects + [AiEvidenceReviewEvent.count, AiDialoguePolicyRevision.count,
      AiDialogueConsentEvent.count, AiDialogueIntakeActivationEvent.count]
  end

  def finish_product_result!(child)
    frame = receive(child)
    check!(frame.fetch("phase") == "product_result_done", "result child did not finish")
    finish(child)
    frame
  end

  def invoke_product_result!(mode, argument)
    child = product_child(mode)
    check!(receive(child).fetch("phase") == "contender_ready", "result child not ready")
    command(child, argument)
    finish_product_result!(child)
  end

  def compete_product_results!(mode, argument)
    children = Array.new(2) { product_child(mode) }
    frames = children.map { |child| receive(child) }
    check!(frames.all? { |f| f.fetch("phase") == "contender_ready" }, "result contenders not ready")
    pids = frames.map { |frame| frame.fetch("backend_pid") }
    check!(pids.uniq.size == 2 && !pids.include?(backend_pid), "result contenders not independent")
    Room.transaction do
      Room.lock.find(@room.id)
      children.each { |child| command(child, argument) }
      wait_for_locks!(pids)
    end
    children.map { |child| finish_product_result!(child) }
  end

  def product_worker_steps(limit:)
    AiWorkspace::DialogueProductWorker.new.run_batch!(actor: @owner, room: @room, limit: limit)
      .map { |step| [step.id, step.state.to_s, step.sequence, step.stop_reason] }
  end

  def product_worker_effects
    [Message.count, Notification.count, AiUsageReservation.order(:id).pluck(:id, :state, :allocated_ticks, :actual_ticks),
      AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count, AiDialogueSimulation.count]
  end

  def finish_product_worker!(child)
    frame = receive(child)
    check!(frame.fetch("phase") == "product_worker_done", "product worker did not finish")
    finish(child)
    frame.fetch("steps")
  end

  def run_product_worker!
    child = product_child("product_worker_batch")
    check!(receive(child).fetch("phase") == "contender_ready", "product worker not ready")
    command(child, "run")
    finish_product_worker!(child)
  end

  def product_worker_after_writer!(rollback: false)
    child = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      yield
      child = product_child("product_worker_one")
      ready = receive(child)
      check!(ready.fetch("phase") == "contender_ready", "product worker contender not ready")
      command(child, "run")
      wait_for_product_lock!(ready.fetch("backend_pid"))
      raise ActiveRecord::Rollback if rollback
    end
    finish_product_worker!(child)
  end

  def product_replay_after_writer!(run, rollback: false)
    child = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      yield
      child = product_child("product_replay")
      ready = receive(child)
      check!(ready.fetch("phase") == "contender_ready", "product replay not ready")
      command(child, run.id)
      wait_for_product_lock!(ready.fetch("backend_pid"))
      raise ActiveRecord::Rollback if rollback
    end
    frame = receive(child)
    check!(frame.fetch("phase") == "product_replay_done" &&
      frame.fetch("status") == (rollback ? "duplicate" : "blocked") &&
      (!rollback || frame.fetch("simulation_id") == run.id), "stale product replay or rollback identity mismatch")
    finish(child)
  end

  # Deliberately no Room.lock in parent: exercise the actual dependency
  # writer lock, not the already-proved product room barrier.
  def product_dependency_source!(rollback: false)
    child = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      yield
      child = product_child("product_source_one")
      ready = receive(child)
      check!(ready.fetch("phase") == "contender_ready", "dependency source contender not ready")
      command(child, "run")
      wait_for_product_lock!(ready.fetch("backend_pid"))
      raise ActiveRecord::Rollback if rollback
    end
    frame = receive(child)
    check!(frame.fetch("phase") == "product_source_done", "dependency source contender failed")
    finish(child)
    frame.fetch("message_id")
  end

  def product_grant!(previous: nil, granted: true)
    AiWorkspace::DialoguePolicyStore.new.record_product_peer_consent!(actor: @peer, room: @room,
      owner_id: @owner.id, expected_revision: 1, expected_event_id: previous, granted: granted, confirmed: true)
  end

  def product_activate!(grant, previous: nil, enabled: true)
    AiWorkspace::DialoguePolicyStore.new.set_product_intake_activation!(actor: @owner, room: @room,
      expected_revision: 1, expected_consent_event_id: grant, expected_activation_event_id: previous,
      enabled: enabled, confirmed: true)
  end

  def product_activation
    AiWorkspace::DialoguePolicyStore.new.observe_product_intake_activation(actor: @owner, room: @room)
  end

  def product_child(mode)
    spawn_child(mode, @room.id.to_s, @owner.id.to_s)
  end

  def wait_for_product_lock!(pid)
    check!(pid != backend_pid, "product contender not independent")
    wait_for_locks!([pid])
    # Verify it is actually blocked by our transaction, not another lock.
    binds = [backend_pid, Integer(pid)].each_with_index.map do |value, index|
      ActiveRecord::Relation::QueryAttribute.new("pid_#{index}", value, ActiveRecord::Type::Integer.new)
    end
    check!(@db.select_value("SELECT $1::integer = ANY(pg_blocking_pids($2::integer))",
      "product parent lock proof", binds) == true, "product contender not blocked by parent")
  end

  def product_source_after_barrier!
    child = nil
    Room.transaction do
      Room.lock.find(@room.id)
      yield
      child = product_child("product_source_one")
      ready = receive(child)
      check!(ready.fetch("phase") == "contender_ready", "product source contender not ready")
      command(child, "run")
      wait_for_product_lock!(ready.fetch("backend_pid"))
    end
    frame = receive(child)
    check!(frame.fetch("phase") == "product_source_done", "product source contender failed")
    finish(child)
    frame.fetch("message_id")
  end

  def check_product_source!(id, activation, grant)
    message = Message.find(id)
    run = AiDialogueSimulation.find_by!(source_message_id: id)
    check!(run.activation_event_id == activation && run.consent_event_id == grant &&
      run.source_version == message.updated_at.utc.iso8601(6) &&
      AiDialogueSimulation.where(source_message_id: id).count == 1 &&
      states(id) == %w[eligible queue_planned] && Notification.exists?(message_id: id),
      "product source lost exact durable binding")
  end

  def check_product_blocked_source!(id)
    check!(Message.exists?(id) && Notification.exists?(message_id: id) &&
      !AiDialogueSimulation.exists?(source_message_id: id), "blocked product source lost ordinary chat or enrolled")
  end

  def claim!(run_id, revision)
    AiWorkspace::PostgresUsageLedger.new.reserve_dialogue_test_attempt!(actor: @owner, room: @room,
      id: run_id, expected_revision: revision, expected_sequence: 4, confirmed: true)
  end

  def source!(body)
    Message.create!(room: @room, user: @peer, body: body, origin: "manual", ai_assisted: false)
  end

  def events(source)
    AiDialogueSimulation.find_by!(source_message_id: source).ai_dialogue_simulation_events.order(:sequence)
  end

  def states(source)
    events(source).pluck(:state)
  end

  def hidden!(source)
    check!(!Message.exists?(source) && !AiDialogueSimulation.exists?(source_message_id: source) &&
      !Notification.exists?(message_id: source), "uncommitted source or journal visible")
  end

  def effects
    [Message.count, Notification.count, AiUsageReservation.count]
  end

  def settle_debounce!
    # Actual wall clock shared by all independent interpreters.
    sleep 2.1
  end

  def backend_pid
    @db.select_value("SELECT pg_backend_pid()").to_i
  end

  def wait_for_locks!(pids)
    Timeout.timeout(15) do
      loop do
        @db.execute("SELECT pg_stat_clear_snapshot()")
        waiting = @db.select_values("SELECT pid FROM pg_stat_activity WHERE wait_event_type = 'Lock'").map(&:to_i)
        break if (pids - waiting).empty?
        sleep 0.05
      end
    end
  end

  def invoke_checkpoint_child!(mode, directory)
    child = spawn_child(mode, directory)
    frame = receive(child)
    check!(frame.fetch("phase") == "checkpoint_done" && frame.fetch("backend_pid") != backend_pid,
      "checkpoint child was not independent")
    finish(child)
    frame
  end

  def spawn_child(mode, *args)
    reader, output = IO.pipe
    input, writer = IO.pipe
    pid = Process.spawn(RbConfig.ruby, File.expand_path(__FILE__), mode, *args, 3 => output, 4 => input, close_others: true)
    output.close
    input.close
    child = Child.new(pid: pid, reader: reader, writer: writer)
    @children << child
    child
  end

  def receive(child)
    line = Timeout.timeout(30) { child.reader.gets }
    check!(line, "child exited before reporting")
    JSON.parse(line)
  end

  def command(child, value)
    child.writer.puts(value)
    child.writer.flush
  end

  def finish(child)
    status = Timeout.timeout(15) { Process.waitpid2(child.pid).last }
    child.pid = nil
    check!(status.success?, "child failed")
    cleanup(child)
  end

  def terminate(child)
    Process.kill("KILL", child.pid)
    status = Timeout.timeout(15) { Process.waitpid2(child.pid).last }
    child.pid = nil
    check!(status.signaled? && status.termsig == Signal.list.fetch("KILL"), "crash was not observed")
    cleanup(child)
  end

  def cleanup(child)
    if child.pid
      begin
        Process.kill("KILL", child.pid)
        Process.waitpid(child.pid)
      rescue Errno::ESRCH, Errno::ECHILD
        # Already exited.
      end
      child.pid = nil
    end
    [child.reader, child.writer].each { |io| io.close unless io.closed? }
  end

  def run_worker
    child = spawn_child("worker_batch")
    check!(receive(child).fetch("phase") == "contender_ready", "worker not ready")
    command(child, "run")
    result = receive(child)
    check!(result.fetch("phase") == "worker_done", "worker did not finish")
    finish(child)
    result.fetch("states")
  end
end

drill = Dia3ProcessDrill.new(database)
if ARGV.empty?
  drill.run
elsif ARGV == ["result_lifecycle"]
  drill.run_result_lifecycle
elsif ARGV == ["checkpoint_lifecycle"]
  drill.run_checkpoint_lifecycle
elsif ARGV == ["supervisor_lifecycle"]
  drill.run_supervisor_lifecycle
elsif ARGV == ["product_claim_lifecycle"]
  drill.run_product_claim_lifecycle
elsif ARGV == ["live_claim_lifecycle"]
  drill.run_live_claim_lifecycle
elsif ARGV == ["live_dispatch_lifecycle"]
  drill.run_live_claim_lifecycle(dispatch: :ok)
elsif ARGV == ["live_dispatch_stop_lifecycle"]
  drill.run_live_claim_lifecycle(dispatch: :stop)
elsif ARGV == ["live_dispatch_overage_lifecycle"]
  drill.run_live_claim_lifecycle(dispatch: :overage)
elsif ARGV == ["live_dispatch_faq_lifecycle"]
  drill.run_live_claim_lifecycle(dispatch: :faq)
elsif ARGV == ["live_reply_lifecycle"]
  drill.run_live_claim_lifecycle(dispatch: :faq, delivery: true)
elsif ARGV == ["live_worker_lifecycle"]
  drill.run_live_claim_lifecycle(dispatch: :faq, delivery: :worker)
elsif %w[live_reply_hold live_reply_one live_reply_read].include?(ARGV.first)
  abort "Unexpected live reply child arguments" unless ARGV.size == 5 && ARGV.drop(1).all? { |id| /\A[1-9][0-9]*\z/.match?(id) }
  drill.live_reply_child_run(*ARGV)
elsif ARGV == ["live_dispatch_retention_lifecycle"]
  drill.run_live_claim_lifecycle(dispatch: :retention)
elsif ARGV == ["live_dispatch_recovery_lifecycle"]
  drill.run_live_claim_lifecycle(dispatch: :recover)
elsif ARGV == ["live_dispatch_crash_lifecycle"]
  drill.run_live_claim_lifecycle(dispatch: :crash)
elsif ARGV.first == "live_response_hold"
  valid_phase = ARGV.size == 3 || (ARGV.size == 4 && ARGV.last == "after_commit")
  abort "Unexpected live response hold arguments" unless valid_phase && ARGV[1, 2].all? { |id| /\A[1-9][0-9]*\z/.match?(id) }
  drill.live_response_hold_child(*ARGV.drop(1))
elsif ARGV.first == "live_response_read"
  abort "Unexpected live response read arguments" unless ARGV.size == 2 && /\A[1-9][0-9]*\z/.match?(ARGV.last)
  drill.live_response_read_child(ARGV.last)
elsif %w[live_claim_hold live_claim_one live_intent_hold live_intent_one].include?(ARGV.first)
  abort "Unexpected live claim child arguments" unless ARGV.size == 3 && ARGV.drop(1).all? { |id| /\A[1-9][0-9]*\z/.match?(id) }
  drill.live_claim_child_run(*ARGV)
elsif ARGV == ["product_dispatch_intent_lifecycle"]
  drill.run_product_dispatch_intent_lifecycle
elsif %w[checkpoint_page checkpoint_hold].include?(ARGV.first)
  abort "Unexpected checkpoint child arguments" unless ARGV.size == 2
  drill.checkpoint_child_run(*ARGV)
elsif %w[product_source_hold product_source_one product_activate product_replay
  product_worker_hold product_worker_one product_worker_batch product_result_hold
  product_result_record product_result_read product_result_discover product_result_discard product_result_retire
  product_claim_hold product_claim_one product_claim_restart
  product_intent_hold product_intent_commit_hold product_intent_restart].include?(ARGV.first)
  abort "Unexpected product child arguments" unless ARGV.size == 3 && ARGV.drop(1).all? { |id| /\A[1-9][0-9]*\z/.match?(id) }
  drill.product_child_run(*ARGV)
else
  abort "Unexpected child arguments" unless ARGV.size == 1
  drill.child_run(ARGV.first)
end
