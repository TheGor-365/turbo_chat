# frozen_string_literal: true

require_relative "lib/dialogue_product_supervisor"

module_ = DialogueProductPreviewSupervisor
begin
  config = module_::Configuration.new(ENV, ARGV)
rescue module_::InvalidConfiguration
  puts JSON.generate(status: "configuration_blocked", ready: false, paid_authorized: false, send_authorized: false)
  exit 4
end

clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
sleeper = ->(seconds) { sleep(seconds) }
child = module_::Child.new(command: [RbConfig.ruby, File.expand_path("dialogue_product_preview.rb", __dir__), "--supervised"],
  clock: clock, sleeper: sleeper)
runner = module_::Runner.new(config: config, child: child, clock: clock, sleeper: sleeper,
  emit: ->(health) { puts JSON.generate(health); $stdout.flush })
Signal.trap("TERM") { runner.request_stop }
Signal.trap("INT") { runner.request_stop }
exit runner.run
