# frozen_string_literal: true

require "net/http"
require "json"
require_relative "pilot_smtp"

# Synchronous Devise delivery only. Never put the API key in mail headers,
# Action Mailer settings, or exception messages.
class PilotMailjet
  class Unconfirmed < StandardError; end

  PREFIX = PilotSmtp::PREFIX
  RECIPIENT = :turbo_chat_pilot_verified_recipient

  def self.configure(devise, env)
    mailer = devise.mailer
    mailer.perform_deliveries = false
    host = env[PREFIX + "HTTPS_HOST"]
    sender = env[PREFIX + "MAIL_FROM"]
    return false unless valid?(host, sender, env)

    mailer.default_url_options = { host: host, protocol: "https" }
    mailer.delivery_method = self
    devise.mailer_sender = sender
    mailer.raise_delivery_errors = true
    mailer.perform_deliveries = true
    true
  end

  def self.valid?(host, sender, env)
    PilotSmtp.valid_identity?(host, sender) && %w[MAILJET_API_KEY MAILJET_SECRET_KEY].all? do |name|
      value = env[PREFIX + name]
      value.is_a?(String) && value.match?(/\A[A-Za-z0-9_-]{16,128}\z/)
    end
  end

  def self.for_recipient(email)
    previous = Thread.current[RECIPIENT]
    Thread.current[RECIPIENT] = email
    yield
  ensure
    Thread.current[RECIPIENT] = previous
  end

  attr_reader :settings

  def initialize(settings = {})
    @settings = settings
    @attempted = false
  end

  def deliver!(mail)
    recipient = Thread.current[RECIPIENT]
    sender = Devise.mailer_sender
    options = Devise.mailer.default_url_options || {}
    raise Unconfirmed if @attempted
    raise Unconfirmed unless recipient.present? && mail.to == [recipient] &&
      mail.cc.blank? && mail.bcc.blank? && mail.from == [sender]
    raise Unconfirmed unless options[:protocol] == "https" && self.class.valid?(options[:host], sender, ENV)

    part = mail.html_part || mail
    raise Unconfirmed unless part.mime_type == "text/html"
    request = Net::HTTP::Post.new("/v3.1/send")
    request.basic_auth(ENV.fetch(PREFIX + "MAILJET_API_KEY"), ENV.fetch(PREFIX + "MAILJET_SECRET_KEY"))
    request["Content-Type"] = "application/json"
    request.body = JSON.generate(Messages: [{
      From: { Email: sender }, To: [{ Email: recipient }], Subject: mail.subject,
      HTMLPart: part.body.decoded, TrackClicks: "disabled", TrackOpens: "disabled"
    }])

    @attempted = true
    response = self.class.connection.request(request)
    raise Unconfirmed unless response.code == "200"
    messages = JSON.parse(response.body).fetch("Messages")
    raise Unconfirmed unless messages.is_a?(Array) && messages.size == 1
    result = messages.first
    recipients = result.fetch("To")
    raise Unconfirmed unless result["Status"] == "success" && recipients.is_a?(Array) && recipients.size == 1
    receipt = recipients.first
    raise Unconfirmed unless receipt["Email"] == recipient && receipt["MessageUUID"].is_a?(String) &&
      receipt["MessageUUID"].present?

    true # Provider acceptance alone does not establish inbox delivery.
  rescue StandardError
    raise Unconfirmed, "Pilot delivery unconfirmed", cause: nil
  end

  def self.connection
    Net::HTTP.new("api.mailjet.com", 443, nil).tap do |http|
      http.use_ssl = true
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.open_timeout = 5
      http.read_timeout = http.write_timeout = 10
      http.max_retries = 0
    end
  end
end
