# frozen_string_literal: true

# Configure only the Devise mailer. The release gate and verified recipient
# checks in PilotAccessLink are independent of this transport configuration.
module PilotSmtp
  PREFIX = "TURBO_CHAT_PILOT_"
  HOST = /\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z/i
  SENDER = /\A[a-z0-9_+-]+(?:\.[a-z0-9_+-]+)*\z/i

  def self.valid_identity?(host, sender)
    return false unless host.is_a?(String) && sender.is_a?(String)
    local, domain = sender.split("@", 2)
    return false unless [host, domain].all? { |value| value && value.bytesize <= 253 && HOST.match?(value) }
    return false unless SENDER.match?(local) && local.bytesize <= 64 && sender.bytesize <= 254

    !domain.casecmp?("example.com")
  end

  def self.configure(devise, env)
    mailer = devise.mailer
    mailer.perform_deliveries = false
    host, address, user, password, sender = %w[HTTPS_HOST SMTP_ADDRESS SMTP_USERNAME SMTP_PASSWORD SMTP_FROM].map do |name|
      env[PREFIX + name]
    end
    return false unless [host, address, user, password, sender].all? { |value| value.present? && !value.match?(/[[:cntrl:]]/) }

    return false unless valid_identity?(host, sender) && address.bytesize <= 253 && HOST.match?(address)

    mailer.default_url_options = { host: host, protocol: "https" }
    mailer.delivery_method = :smtp
    mailer.smtp_settings = {
      address: address, port: 587, domain: host, user_name: user, password: password,
      authentication: :plain, enable_starttls: true, enable_starttls_auto: false,
      openssl_verify_mode: "peer", open_timeout: 5, read_timeout: 10
    }
    devise.mailer_sender = sender
    mailer.raise_delivery_errors = true
    mailer.perform_deliveries = true
    true
  end
end
