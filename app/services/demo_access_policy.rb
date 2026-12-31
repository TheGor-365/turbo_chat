# frozen_string_literal: true

# R1 restricted-demo account lifecycle policy. There is no validated production
# delivery or email identity proof, so neither public signup nor email-based account
# recovery may be presented as operational in RAILS_ENV=production.
#
# Deliberately no ENV flag override: enabling either action requires a future
# reviewed code change and actual delivery/account-recovery acceptance.
# Development and test continue to use ordinary Devise flows.
class DemoAccessPolicy
  # No environment toggle. Review the pilot release before exposing setup.
  def self.pilot_setup_available?
    false
  end

  def self.signup_available?(environment: Rails.env)
    environment.to_s != "production"
  end

  def self.password_recovery_available?(environment: Rails.env)
    environment.to_s != "production"
  end
end
