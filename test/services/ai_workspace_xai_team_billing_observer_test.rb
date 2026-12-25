# frozen_string_literal: true

require "test_helper"

class XaiTeamBillingObserverTest < ActiveSupport::TestCase
  Observer = AiWorkspace::XaiTeamBillingObserver
  Verifier = AiWorkspace::XaiAccountProfileVerifier
  Response = Struct.new(:code, :body)
  TEAM = "65c1e471-205f-4566-9c5a-07198bcdf4ce"
  POSTPAID = "/v1/billing/teams/#{TEAM}/postpaid/spending-limits"
  PREPAID = "/v1/billing/teams/#{TEAM}/prepaid/balance"
  INVOICE = "/v1/billing/teams/#{TEAM}/postpaid/invoice/preview"

  def setup
    @now = Time.utc(2026, 12, 25, 12)
    @saved = ["XAI_API_KEY", Observer::MANAGEMENT_KEY_ENV].to_h { |key| [key, ENV[key]] }
    ENV["XAI_API_KEY"] = "xai-fixture-inference-never-real"
    ENV[Observer::MANAGEMENT_KEY_ENV] = "fixture-management-never-real"
    @requests = []
    @responses = {
      POSTPAID => {"spendingLimits" => {"effectiveHardSl" => {"val" => "22500"},
        "effectiveSl" => {"val" => "20000"}}},
      PREPAID => {"total" => {"val" => "-1000"},
        "changes" => [{"teamId" => TEAM, "invoiceNumber" => "fixture-private-invoice",
          "paymentProcessor" => {"kind" => "fixture-private-processor"}}]},
      INVOICE => {"coreInvoice" => {"prepaidCredits" => {"val" => "-800"},
        "prepaidCreditsUsed" => {"val" => "200"}},
        "effectiveSpendingLimit" => "20000", "billingCycle" => {"year" => 2026, "month" => 12}}
    }
  end

  def teardown
    @saved.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  # Synthetic row shaped as live evidence for the protected operator path.
  # No provider is called; the transport below is always injected and
  # explicitly reports fixture_observed, never live billing proof.
  def profile!(team: TEAM, origin: "live_api", expires_at: @now + 5.minutes)
    catalog = {model_catalog_id: Verifier::MODEL, model_aliases: [Verifier::MODEL],
      model_fingerprint: "fixture-model", model_input_modalities: ["text"],
      model_output_modalities: ["text"],
      model_pricing: Verifier::PRICE_FIELDS.to_h { |field| [field, 1] }.merge("unit" => "usd_cents_per_100m_tokens")}
    identity = {provider: "xai", model: Verifier::MODEL, verification_origin: origin,
      credential_fingerprint: Verifier.credential_fingerprint(ENV.fetch("XAI_API_KEY")),
      provider_api_key_id: "fixture-key-id", provider_user_id: "fixture-user-id", provider_team_id: team,
      zdr_status: "zdr", api_key_acls: ["api-key:model:#{Verifier::MODEL}", "api-key:endpoint:*"],
      model_catalog_fingerprint: Verifier.model_catalog_fingerprint_for(**catalog),
      verified_at: @now - 1.minute, expires_at: expires_at}
    AiDialogueProviderProfile.create!(**identity, **catalog,
      profile_fingerprint: Verifier.profile_fingerprint_for(**identity))
  end

  def observer(after_request: nil)
    Observer.new(clock: -> { @now }, transport: lambda { |request|
      @requests << request
      body = @responses.fetch(request.path)
      after_request&.call(request)
      body.is_a?(Response) ? body : Response.new("200", JSON.generate(body))
    })
  end

  def observe(service = observer, confirmed: true)
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      service.observe_team_billing!(confirmed: confirmed)
    end
  end

  def assert_no_authority(result)
    %i[account_cap_verified prepaid_auto_topup_verified exact_quote_verified
      per_request_billing_verified settlement_authorized paid_authorized send_authorized].each do |flag|
      refute result.fetch(flag)
    end
  end

  test "reads exact team's three billing endpoints and distinguishes reported amounts from spend authority" do
    row = profile!
    assert row.integrity_valid?
    result = nil
    assert_no_difference ["AiDialogueProviderProfile.count", "AiUsageReservation.count", "Message.count"] do
      result = observe
    end
    assert_equal :fixture_observed, result.fetch(:status)
    assert_equal row.profile_fingerprint, result.fetch(:profile_fingerprint)
    assert_equal [22_500, 20_000, -1_000, -800, 200, 20_000, 2026, 12],
      result.values_at(:effective_postpaid_hard_limit_cents, :effective_postpaid_soft_limit_cents,
        :prepaid_total_reported_cents, :invoice_prepaid_credits_reported_cents,
        :invoice_prepaid_credits_used_cents, :invoice_effective_postpaid_limit_cents,
        :invoice_billing_cycle_year, :invoice_billing_cycle_month)
    assert_equal [POSTPAID, PREPAID, INVOICE], @requests.map(&:path)
    assert @requests.all? { |request| request.method == "GET" && request.body.nil? }
    assert @requests.all? { |request| request["Authorization"] == "Bearer fixture-management-never-real" }
    assert @requests.all? { |request| request["Accept-Encoding"] == "identity" }
    assert_no_authority result
    rendered = JSON.generate(result)
    ["fixture-management-never-real", "xai-fixture-inference-never-real", TEAM,
      "fixture-private-invoice", "fixture-private-processor"].each { |secret| refute_includes rendered, secret }
  end

  test "zero postpaid or signed prepaid value alone never verifies an all-in ceiling" do
    profile!
    @responses[POSTPAID]["spendingLimits"]["effectiveSl"]["val"] = "0"
    @responses[PREPAID]["total"]["val"] = "300"
    @responses[INVOICE]["coreInvoice"]["prepaidCredits"]["val"] = "500"
    result = observe
    assert_equal :fixture_observed, result[:status]
    assert_equal 0, result[:effective_postpaid_soft_limit_cents]
    assert_equal 300, result[:prepaid_total_reported_cents]
    assert_equal 500, result[:invoice_prepaid_credits_reported_cents]
    assert_no_authority result
  end

  test "no confirmation no management key or reused inference key prevents even a first GET" do
    profile!
    assert_raises(AiWorkspace::Errors::Unauthorized) { observe(confirmed: false) }
    assert_raises(AiWorkspace::Errors::Unauthorized) { observer.observe_team_billing!(confirmed: true) }
    ENV.delete(Observer::MANAGEMENT_KEY_ENV)
    assert_equal :management_credential_missing, observe[:reason]
    ENV[Observer::MANAGEMENT_KEY_ENV] = ENV.fetch("XAI_API_KEY")
    assert_equal :invalid_management_credential, observe[:reason]
    assert_empty @requests
  end

  test "expired fixture invalid or path-like team evidence cannot reach management host" do
    profile!(origin: "test_fixture")
    assert_equal :profile_not_current, observe[:reason]
    profile!(expires_at: @now - 1.second)
    assert_equal :profile_not_current, observe[:reason]
    profile!(team: "../other-team?key=wrong")
    assert_equal :invalid_team_identity, observe[:reason]
    assert_empty @requests
  end

  test "credential rotation or expired profile during first GET discards partial evidence" do
    profile!
    key = ENV.fetch(Observer::MANAGEMENT_KEY_ENV)
    result = observe(observer(after_request: ->(_request) { ENV[Observer::MANAGEMENT_KEY_ENV] = "fixture-rotated-never-real" }))
    assert_equal :profile_changed, result[:reason]
    assert_equal [POSTPAID], @requests.map(&:path)
    refute result.key?(:effective_postpaid_soft_limit_cents)
    ENV[Observer::MANAGEMENT_KEY_ENV] = key
    @requests.clear
    result = observe(observer(after_request: ->(_request) { @now += 6.minutes }))
    assert_equal :profile_changed, result[:reason]
    assert_equal [POSTPAID], @requests.map(&:path)
    assert_no_authority result
  end

  test "malformed missing inconsistent duplicate or oversize billing data fails closed" do
    profile!
    invalid_limits = [
      {"effectiveHardSl" => {"val" => "10"}},
      {"effectiveHardSl" => {"val" => "-1"}, "effectiveSl" => {"val" => "0"}},
      {"effectiveHardSl" => {"val" => "10"}, "effectiveSl" => {"val" => 0}},
      {"effectiveHardSl" => {"val" => "10"}, "effectiveSl" => {"val" => "11"}},
      {"effectiveHardSl" => {"val" => "9000000000000001"}, "effectiveSl" => {"val" => "10"}}
    ]
    invalid_limits.each do |limits|
      @responses[POSTPAID] = {"spendingLimits" => limits}
      result = observe
      assert_equal :invalid_response, result[:reason]
      refute result.key?(:effective_postpaid_hard_limit_cents)
      assert_no_authority result
    end
    @responses[POSTPAID] = Response.new("200", '{"spendingLimits":{"effectiveHardSl":{"val":"10"},"effectiveSl":{"val":"1","val":"2"}}}')
    assert_equal :invalid_response, observe[:reason]
    @responses[POSTPAID] = Response.new("200", " " * (Observer::RESPONSE_MAX_BYTES + 1))
    assert_equal :invalid_response, observe[:reason]
    assert @requests.all? { |request| request.path == POSTPAID }
  end

  test "redirect failure or prepaid endpoint mismatch never returns partial amounts" do
    profile!
    original = @responses.fetch(PREPAID)
    [Response.new("302", "{}"), Response.new("403", "{}"),
      {"total" => {"val" => "1.25"}, "changes" => []},
      {"total" => {"val" => "-1000"}, "changes" => [{"teamId" => "wrong-team"}]}].each do |response|
      @responses[PREPAID] = response
      result = observe
      assert_equal :unavailable, result[:status]
      refute result.key?(:effective_postpaid_soft_limit_cents)
      refute result.key?(:prepaid_total_reported_cents)
      assert_no_authority result
    end
    @responses[PREPAID] = original
    assert_equal :fixture_observed, observe[:status]
    assert @requests.all? { |request| [POSTPAID, PREPAID, INVOICE].include?(request.path) && request.method == "GET" }
  end

  test "invoice preview mismatch or malformed cents discards the complete snapshot" do
    profile!
    original = @responses.fetch(INVOICE)
    [
      Response.new("302", "{}"),
      {"coreInvoice" => {"prepaidCredits" => {"val" => "-1"},
        "prepaidCreditsUsed" => {"val" => "1.5"}}, "effectiveSpendingLimit" => "20000",
        "billingCycle" => {"year" => 2026, "month" => 12}},
      {"coreInvoice" => {"prepaidCredits" => {"val" => "-1"},
        "prepaidCreditsUsed" => {"val" => "1"}}, "effectiveSpendingLimit" => "-1",
        "billingCycle" => {"year" => 2026, "month" => 12}},
      {"coreInvoice" => {"prepaidCredits" => {"val" => "-1"},
        "prepaidCreditsUsed" => {"val" => "1"}}, "effectiveSpendingLimit" => "20000",
        "billingCycle" => {"year" => 2026, "month" => 13}}
    ].each do |response|
      @responses[INVOICE] = response
      result = observe
      assert_equal :unavailable, result[:status]
      refute result.key?(:effective_postpaid_soft_limit_cents)
      refute result.key?(:prepaid_total_reported_cents)
      refute result.key?(:invoice_prepaid_credits_reported_cents)
      assert_no_authority result
    end
    @responses[INVOICE] = original
    assert_equal :fixture_observed, observe[:status]
  end
end
