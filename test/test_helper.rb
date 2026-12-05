ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"

class ActiveSupport::TestCase
  # Run tests in parallel with specified workers
  parallelize(workers: :number_of_processors)

  # CI Chrome workers have independent PostgreSQL databases, so their room/user
  # IDs can collide. Redis keys AND pub/sub channels must be isolated: Redis
  # SELECT separates stored keys, but does not scope pub/sub by database.
  # Only the disposable CI Redis service is eligible; local and production
  # configuration and the cross-process transport acceptance remain unchanged.
  parallelize_setup do |worker|
    next unless ENV["CI_REDIS_WORKER_ISOLATION"] == "1"

    unless ENV["CI"] == "true" && ENV["RAILS_ENV"] == "test" &&
        ENV["SYSTEM_TEST_REALTIME"] == "1" && ENV["REDIS_CABLE_INTEGRATION"] == "1" &&
        ENV["REDIS_URL"] == "redis://localhost:6379/4" && (0...4).cover?(worker)
      raise "CI Redis worker isolation requires the dedicated test service and four workers"
    end

    database = 5 + worker
    url = "redis://localhost:6379/#{database}"
    prefix = "turbo_chat_ci_worker_#{worker}"
    ENV["REDIS_URL"] = url
    # Rails loads cable.yml before forking; update its already-loaded config
    # before the first browser/server subscription in this worker.
    cable = ActionCable.server.config.cable
    raise "Expected Redis cable adapter" unless cable.fetch("adapter") == "redis"

    ActionCable.server.config.cable = cable.merge("url" => url, "channel_prefix" => prefix)
    warn "CI_REDIS_WORKER_ISOLATION worker=#{worker} db=#{database} cable_prefix=#{prefix}"
  end

  # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
  fixtures :all

  setup do
    Rails.cache.clear
  end

  # Add more helper methods to be used by all tests here...
end
