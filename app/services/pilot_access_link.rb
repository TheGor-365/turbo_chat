# frozen_string_literal: true

require Rails.root.join("lib/pilot_mailjet")

# Trusted operator only, after independent verification of the recipient.
# Both initial password setup and later recovery use Devise's single token.
class PilotAccessLink
  class Refused < StandardError; end

  def self.eligible?(account)
    cohort = PilotCohortAccess.new
    account&.user? && cohort.configured? && cohort.restricted?(account) && cohort.valid?
  end

  def self.issue!(user_id:, verified_email:)
    raise Refused unless DemoAccessPolicy.password_recovery_available?
    raise Refused unless user_id.is_a?(Integer) && user_id.positive?
    raise Refused unless verified_email.is_a?(String) && verified_email.present?

    raise Refused unless transport_ready?
    options = Devise.mailer.default_url_options || {}
    raise Refused unless options[:protocol] == "https" && options[:host].present?

    account = User.find_by(id: user_id)
    raise Refused unless eligible?(account) && account.email == verified_email

    # Reserve the full interval from issuance, even across clock boundaries
    # or when the transport cannot confirm delivery.
    digest = Digest::SHA256.hexdigest("user:#{user_id}")
    key = "throttle:v1:pilot_access_link:cooldown:#{digest}"
    raise Refused unless Rails.cache.write(key, 1, expires_in: 5.minutes, unless_exist: true)

    if Devise.mailer.delivery_method == PilotMailjet
      PilotMailjet.for_recipient(verified_email) { account.send_reset_password_instructions }
    else
      account.send_reset_password_instructions
    end
    nil # Never return the raw Devise token to the caller.
  end

  def self.transport_ready?
    mailer = Devise.mailer
    return false unless mailer.perform_deliveries && mailer.raise_delivery_errors
    return true if Rails.env.test? && mailer.delivery_method == :test
    return false unless Rails.env.production?
    if mailer.delivery_method == PilotMailjet
      return PilotMailjet.valid?((mailer.default_url_options || {})[:host], Devise.mailer_sender, ENV)
    end
    return false unless mailer.delivery_method == :smtp

    settings = mailer.smtp_settings
    sender = Devise.mailer_sender
    sender.is_a?(String) && sender.match?(/\A[^\s@<>,]+@[^\s@<>,]+\.[a-zA-Z]{2,}\z/) &&
      !sender.downcase.end_with?("@example.com") &&
      settings.values_at(:address, :user_name, :password).all?(&:present?) &&
      settings[:enable_starttls] == true && settings[:openssl_verify_mode] == "peer"
  end
  private_class_method :transport_ready?
end
