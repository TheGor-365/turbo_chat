# frozen_string_literal: true

# Real PostgreSQL 18 + synthetic private bytes only. Never use an app DB.
require "digest"
require "tmpdir"
require_relative "../lib/recovery/write_fence"

unless ENV["GITHUB_ACTIONS"] == "true" &&
    ENV["RAILS_ENV"] == "test" &&
    ENV["RECOVERY_FENCE_DRILL_DB"] == "turbo_chat_recovery_fence_ci" &&
    ENV["DATABASE_URL"] == "postgresql://postgres:postgres@127.0.0.1:5432/turbo_chat_recovery_fence_ci"
  abort "Refusing non-disposable recovery fence drill"
end

def connect
  PG.connect(host: "127.0.0.1", port: 5432, user: "postgres",
    password: "postgres", dbname: "turbo_chat_recovery_fence_ci", connect_timeout: 5)
end

def fence
  Recovery::WriteFence.new(connect: method(:connect))
end

def check(condition, label)
  raise "FAIL: #{label}" unless condition
end

def expect_busy(label)
  yield
  raise "FAIL: #{label}: lock unexpectedly granted"
rescue Recovery::WriteFence::Busy
  puts "PASS: #{label}"
end

def bytes(id)
  "synthetic-private-attachment:#{id}\n"
end

def put_row(connection, id)
  connection.exec_params("INSERT INTO recovery_pairs (id, digest) VALUES ($1, $2)",
    [id, Digest::SHA256.hexdigest(bytes(id))])
end

def put_file(root, id)
  File.binwrite(File.join(root, id), bytes(id))
end

def validate_pair!(connection, root)
  rows = connection.exec("SELECT id, digest FROM recovery_pairs ORDER BY id").to_a
  expected = rows.map { |row| row.fetch("id") }
  valid = rows.all? do |row|
    path = File.join(root, row.fetch("id"))
    File.file?(path) && !File.symlink?(path) &&
      Digest::SHA256.file(path).hexdigest == row.fetch("digest")
  end
  unless Dir.children(root).sort == expected.sort && valid
    raise "incomplete DB/media pair"
  end
  expected
end

# Hold a real shared PostgreSQL lock across an autocommitted row and a later
# filesystem write. The explicit pipes remove timing assumptions in assertions.
def start_writer(root, id)
  ready_r, ready_w = IO.pipe
  release_r, release_w = IO.pipe
  pid = fork do
    ready_r.close
    release_w.close
    begin
      fence.with_writer do |connection|
        put_row(connection, id)
        ready_w.write("R")
        ready_w.close
        raise "writer release missing" unless release_r.read(1) == "G"
        put_file(root, id)
      end
      exit! 0
    rescue StandardError => error
      warn "synthetic writer failed: #{error.class}"
      exit! 1
    end
  end
  ready_w.close
  release_r.close
  { pid: pid, ready: ready_r, release: release_w }
end

def await_ready(writer)
  check(IO.select([writer.fetch(:ready)], nil, nil, 15), "writer readiness deadline")
  check(writer.fetch(:ready).read(1) == "R", "writer committed row under shared lock")
  writer.fetch(:ready).close
end

def drain(writer)
  writer.fetch(:release).write("G")
  writer.fetch(:release).close
  _pid, status = Process.wait2(writer.fetch(:pid))
  writer[:pid] = nil
  check(status.success?, "writer completed DB + disk work")
end

def crash(writer)
  Process.kill("KILL", writer.fetch(:pid))
  _pid, status = Process.wait2(writer.fetch(:pid))
  writer[:pid] = nil
  check(status.signaled?, "writer was actually killed")
end

def reap(writer)
  if writer[:pid]
    begin
      Process.kill("KILL", writer[:pid])
      Process.waitpid(writer[:pid])
    rescue Errno::ESRCH, Errno::ECHILD
      # Already exited.
    end
  end
  %i[ready release].each do |key|
    io = writer[key]
    io.close if io && !io.closed?
  end
end

db = connect
begin
  check(db.db == "turbo_chat_recovery_fence_ci", "disposable DB identity")
  check(db.server_version / 10_000 == 18, "PostgreSQL 18 major")
  db.exec("CREATE TABLE recovery_pairs (id text PRIMARY KEY, digest text NOT NULL)")
ensure
  db.finish
end

Dir.mktmpdir("tc-recovery-fence-ci-") do |root|
  writers = []
  begin
    writers << start_writer(root, "writer-one")
    await_ready(writers.last)
    writers << start_writer(root, "writer-two")
    await_ready(writers.last)
    expect_busy("exclusive snapshot refuses two unfinished writers") do
      fence.with_snapshot(timeout_ms: 150) { raise "snapshot must not run" }
    end
    drain(writers.first)
    expect_busy("exclusive snapshot still refuses the remaining writer") do
      fence.with_snapshot(timeout_ms: 150) { raise "snapshot must not run" }
    end
    drain(writers.last)

    fence.with_snapshot do |connection|
      check(validate_pair!(connection, root) == %w[writer-one writer-two],
        "two complete DB/media pairs")
      expect_busy("snapshot excludes new shared writer") do
        fence.with_writer(timeout_ms: 150) { raise "writer must not run" }
      end
      expect_busy("snapshot excludes another snapshot") do
        fence.with_snapshot(timeout_ms: 150) { raise "second snapshot must not run" }
      end
    end
    puts "PASS: drained writers yield one coherent synthetic recovery unit"

    writers << start_writer(root, "crashed-writer")
    await_ready(writers.last)
    crash(writers.last)
    fence.with_snapshot do |connection|
      begin
        validate_pair!(connection, root)
        raise "FAIL: incomplete pair accepted after writer crash"
      rescue RuntimeError => error
        raise unless error.message == "incomplete DB/media pair"
      end
    end
    puts "PASS: killed session releases lock, but incomplete DB/media pair is rejected"

    # Explicit test-only reconciliation of the known fixture, never an
    # automatic repair of unknown production data.
    fence.with_writer { |_connection| put_file(root, "crashed-writer") }
    fence.with_snapshot do |connection|
      check(validate_pair!(connection, root) == %w[crashed-writer writer-one writer-two],
        "coherent pair after explicit fixture reconciliation")
    end
    begin
      fence.with_snapshot { raise "deliberate snapshot exception" }
    rescue RuntimeError => error
      raise unless error.message == "deliberate snapshot exception"
    end
    fence.with_writer { |connection| check(validate_pair!(connection, root).length == 3, "lock released on exception") }
    puts "PASS: explicit reconciliation and exception cleanup"
  ensure
    writers.each { |writer| reap(writer) }
  end
end

puts "PASS: PostgreSQL 18 recovery fence drill (cooperative synthetic writers only)"
