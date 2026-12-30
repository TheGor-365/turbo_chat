# frozen_string_literal: true

namespace :pilot do
  desc "Prepare the first closed DM from protected stdin (owner then customer, one address per line)"
  task prepare_pair: :environment do
    begin
      raise PilotPairProvisioner::Refused if $stdin.tty?

      lines = $stdin.read(514).to_s.lines(chomp: true)
      raise PilotPairProvisioner::Refused unless lines.size == 2 && $stdin.eof?

      setting = PilotPairProvisioner.call(owner_email: lines.first, customer_email: lines.last)
      puts "PILOT_PAIR_PREPARED=#{setting}"
    rescue StandardError
      abort "PILOT_PAIR_UNCONFIRMED: inspect current state before any retry"
    end
  end
end
