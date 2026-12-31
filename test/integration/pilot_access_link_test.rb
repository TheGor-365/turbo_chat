# frozen_string_literal: true

require "test_helper"
require "minitest/mock"
require "nokogiri"
require Rails.root.join("lib/pilot_smtp")

class PilotAccessLinkTest < ActionDispatch::IntegrationTest
  setup do
    @owner = users(:one)
    @customer = users(:two)
    @room = Room.create_private_room([@owner, @customer],
      "private_#{[@owner.id, @customer.id].sort.join('_')}")
    @previous = ENV[PilotCohortAccess::ENV_KEY]
    ENV[PilotCohortAccess::ENV_KEY] = [@room.id, @owner.id, @customer.id].join(":")
    @options = Devise.mailer.default_url_options
    Devise.mailer.default_url_options = { host: "example.test", protocol: "https" }
  end

  teardown do
    ENV[PilotCohortAccess::ENV_KEY] = @previous
    Devise.mailer.default_url_options = @options
  end

  test "operator link reaches only the intended account and is single use" do
    token = issue_token
    assert_raises(PilotAccessLink::Refused) { issue }
    get edit_user_password_path, params: { reset_password_token: token }
    assert_response :success
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    change_password(token)
    assert_response :redirect
    assert @customer.reload.valid_password?("Changed-secret-2026")
    delete destroy_user_session_path
    change_password(token)
    assert_response :not_found
  end

  test "expired invitation cannot open the edit form or change a password" do
    token = issue_token
    travel_to(Devise.reset_password_within.from_now + 1.minute) do
      get edit_user_password_path, params: { reset_password_token: token }
      assert_response :not_found
      change_password(token)
      assert_response :not_found
    end
  end

  test "membership removal after delivery prevents consumption" do
    token = issue_token
    digest = @customer.reload.encrypted_password
    @room.participants.find_by!(user: @owner).destroy!
    change_password(token)
    assert_response :not_found
    assert_equal digest, @customer.reload.encrypted_password
  end

  test "no public initiation, outsider, unverified recipient or production bypass" do
    post user_password_path, params: { user: { email: @customer.email } }
    assert_response :not_found
    outsider = User.create!(email: "third@example.test", password: "Outside-fixture-2026")
    assert_raises(PilotAccessLink::Refused) { issue(outsider) }
    assert_raises(PilotAccessLink::Refused) { issue(@customer, @owner.email) }
    DemoAccessPolicy.stub(:password_recovery_available?, false) do
      assert_raises(PilotAccessLink::Refused) { issue }
    end
    Devise.mailer.default_url_options = { host: "example.test", protocol: "http" }
    assert_raises(PilotAccessLink::Refused) { issue }
    assert_nil @customer.reload.reset_password_token
    assert_nil outsider.reload.reset_password_token
    assert_empty ActionMailer::Base.deliveries
  end

  test "pilot mail binds HTTPS links to a bare host and requires authenticated STARTTLS" do
    transport = Struct.new(:perform_deliveries, :default_url_options, :delivery_method,
      :smtp_settings, :raise_delivery_errors).new
    devise = Struct.new(:mailer, :mailer_sender).new(transport)
    settings = {
      "HTTPS_HOST" => "chat.pilot.test", "SMTP_ADDRESS" => "smtp.pilot.test",
      "SMTP_USERNAME" => "pilot", "SMTP_PASSWORD" => "fixture-only", "SMTP_FROM" => "access@pilot.test"
    }.transform_keys { |name| PilotSmtp::PREFIX + name }

    assert PilotSmtp.configure(devise, settings)
    assert_equal({ host: "chat.pilot.test", protocol: "https" }, transport.default_url_options)
    assert_equal "access@pilot.test", devise.mailer_sender
    assert_equal :smtp, transport.delivery_method
    assert_equal [587, true, false, "peer"], transport.smtp_settings.values_at(
      :port, :enable_starttls, :enable_starttls_auto, :openssl_verify_mode)
    assert transport.perform_deliveries && transport.raise_delivery_errors
    refute DemoAccessPolicy.password_recovery_available?(environment: "production")

    { "HTTPS_HOST" => "chat.pilot.test@other.test/path", "SMTP_PASSWORD" => "",
      "SMTP_ADDRESS" => "smtp://other.test", "SMTP_FROM" => "hello@pilot.test\r\nBcc: extra@pilot.test" }.each do |key, value|
      transport.perform_deliveries = true
      refute PilotSmtp.configure(devise, settings.merge(PilotSmtp::PREFIX + key => value))
      refute transport.perform_deliveries
    end
  end

  private

  def issue(user = @customer, email = user.email)
    PilotAccessLink.issue!(user_id: user.id, verified_email: email)
  end

  def issue_token
    assert_difference("ActionMailer::Base.deliveries.size", 1) { assert_nil issue }
    mail = ActionMailer::Base.deliveries.last
    assert_equal [@customer.email], mail.to
    link = Nokogiri::HTML(mail.body.decoded).at_css("a[href*='reset_password_token']")
    uri = URI.parse(link["href"])
    assert_equal "https", uri.scheme
    assert_equal "example.test", uri.host
    URI.decode_www_form(uri.query).to_h.fetch("reset_password_token")
  end

  def change_password(token)
    put user_password_path, params: { user: { reset_password_token: token,
      password: "Changed-secret-2026", password_confirmation: "Changed-secret-2026" } }
  end
end
