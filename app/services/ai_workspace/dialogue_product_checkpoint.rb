# frozen_string_literal: true

require "json"
require "tempfile"
require "time"

module AiWorkspace
  # C2-READY-04b.6b.2a: a checkpoint for ONE explicitly provisioned
  # preview supervisor directory, not a distributed lock or queue.
  # Journal transitions commit independently. A crash before replacing
  # the cursor replays a bounded portion of the sweep; each transition
  # revalidates the durable journal. Never skip uncommitted work.
  class DialogueProductCheckpoint
    class Busy < StandardError; end
    VERSION = 1
    MAX_BYTES = 2048
    STATE_FILE = "dialogue-product-checkpoint.json"
    LOCK_FILE = "dialogue-product-checkpoint.lock"

    def run!(directory:, expected_database:, confirmed:, max_pages: DialogueProductRunner::MAX_PAGES,
        page_limit: DialogueProductCycle::MAX_SCOPES)
      runner = DialogueProductRunner.new
      runner.preflight!(expected_database: expected_database, confirmed: confirmed)
      validate_directory!(directory)
      lock_path = File.join(directory, LOCK_FILE)
      File.open(lock_path, File::RDWR | File::CREAT | File::NOFOLLOW | File::NONBLOCK, 0o600) do |lock|
        validate_file!(lock)
        raise Busy, "Product preview checkpoint is busy." unless lock.flock(File::LOCK_EX | File::LOCK_NB)

        state_path = File.join(directory, STATE_FILE)
        cursor = read_cursor(state_path, expected_database)
        report = runner.run!(expected_database: expected_database, confirmed: confirmed,
          max_pages: max_pages, page_limit: page_limit, cursor: cursor)
        # Record success only after the bounded traversal returns. A
        # failed cycle leaves the previous cursor and timestamp intact.
        replace!(directory, state_path, expected_database, report.next_cursor)
        report
      end
    end

    private

    def validate_directory!(directory)
      invalid! unless directory.instance_of?(String) && directory.start_with?("/") &&
        File.realpath(directory) == directory
      stat = File.stat(directory)
      invalid! unless stat.directory? && stat.uid == Process.euid && (stat.mode & 0o077).zero?
    end

    def validate_file!(file)
      stat = file.stat
      invalid! unless stat.file? && stat.uid == Process.euid && (stat.mode & 0o077).zero? && stat.nlink == 1
    end

    def valid_cursor?(cursor)
      cursor.nil? || (cursor.instance_of?(Array) && cursor.size == 2 &&
        cursor.all? { |id| id.instance_of?(Integer) && id.between?(1, 9_007_199_254_740_991) })
    end

    def read_cursor(path, database)
      File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
        validate_file!(file)
        bytes = file.read(MAX_BYTES + 1)
        invalid! unless bytes && bytes.bytesize.between?(1, MAX_BYTES)
        state = JSON.parse(bytes)
        invalid! unless state.instance_of?(Hash) && state.keys.sort == %w[cursor database last_completed_at version] &&
          state["version"].eql?(VERSION) && state["database"] == database && valid_cursor?(state["cursor"]) &&
          state["last_completed_at"].instance_of?(String) &&
          state["last_completed_at"].match?(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\z/)
        Time.iso8601(state["last_completed_at"])
        state["cursor"]
      end
    rescue Errno::ENOENT
      nil
    rescue JSON::ParserError, ArgumentError
      invalid!
    end

    def replace!(directory, path, database, cursor)
      invalid! unless valid_cursor?(cursor)
      data = JSON.generate(version: VERSION, database: database, cursor: cursor,
        last_completed_at: Time.now.utc.iso8601)
      Tempfile.create([".dialogue-product-", ".tmp"], directory) do |file|
        file.chmod(0o600)
        file.write(data)
        file.flush
        file.fsync
        File.rename(file.path, path)
        # Persist directory entry replacement as well as file contents.
        File.open(directory, File::RDONLY) { |dir| dir.fsync }
      end
    end

    def invalid!
      raise Errors::InvalidSelection, "Invalid product preview checkpoint."
    end
  end
end
