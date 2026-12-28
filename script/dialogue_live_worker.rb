#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "lib/dialogue_live_worker_process"

begin
  DialogueLiveWorkerProcess::Configuration.new(ENV)
rescue DialogueLiveWorkerProcess::InvalidConfiguration
  warn({status: "configuration_blocked", paid_authorized: false, send_authorized: false}.to_json)
  exit 4
end

require_relative "../config/environment"

config = DialogueLiveWorkerProcess::Configuration.new(ENV)
runner = DialogueLiveWorkerProcess::Runner.new(
  config: config,
  tick: -> { AiWorkspace::DialogueProductWorker.new.run_live_once!(confirmed: true) },
  emit: ->(payload) { puts(payload.to_json); STDOUT.flush }
)

Signal.trap("TERM") { runner.request_stop }
Signal.trap("INT") { runner.request_stop }

exit runner.run
