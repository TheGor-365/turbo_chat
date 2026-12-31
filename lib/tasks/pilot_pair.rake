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

  desc "Issue one access or recovery link via protected stdin (user ID then independently verified email)"
  task issue_link: :environment do
    begin
      raise PilotAccessLink::Refused if $stdin.tty?

      lines = $stdin.read(320).to_s.lines(chomp: true)
      raise PilotAccessLink::Refused unless lines.size == 2 && $stdin.eof? && lines.first.match?(/\A[1-9]\d{0,15}\z/)

      PilotAccessLink.issue!(user_id: Integer(lines.first, 10), verified_email: lines.last)
      puts "PILOT_LINK_SUBMITTED: receipt not verified"
    rescue StandardError
      abort "PILOT_LINK_UNCONFIRMED: inspect delivery before any retry"
    end
  end
end
