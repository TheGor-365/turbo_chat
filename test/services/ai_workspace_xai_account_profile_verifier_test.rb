# frozen_string_literal: true

require "test_helper"

class XaiAccountProfileVerifierTest < ActiveSupport::TestCase
  FakeResponse = Struct.new(:code, :body)

  def setup
    @now = Time.utc(2026, 12, 12, 12, 0, 0)
    @requests = []
    @responses = valid_responses
    @old_api_key = ENV["XAI_API_KEY"]
    ENV["XAI_API_KEY"] = "xai-test-key-never-real"
  end

  def teardown
    @old_api_key.nil? ? ENV.delete("XAI_API_KEY") : ENV["XAI_API_KEY"] = @old_api_key
  end

  def valid_responses
    {
      "/v1/api-key" => {
        "api_key_id" => "key-123", "user_id" => "user-123", "team_id" => "team-123",
        "acls" => ["api-key:model:*", "api-key:endpoint:*"],
        "team_blocked" => false, "api_key_blocked" => false, "api_key_disabled" => false
      },
      "/v1/me" => {
        "user_id" => "user-123", "team_id" => "team-123", "zdr_status" => "zdr",
        "team_blocked" => false,
        "api_key" => {"api_key_id" => "key-123", "blocked" => false, "disabled" => false,
          "redacted_api_key" => "xai-...real"}
      },
      "/v1/language-models/grok-4.3" => {
          "id" => "grok-4.3", "aliases" => ["grok-4.3-latest"], "fingerprint" => "fp-model-123",
          "owned_by" => "xai", "input_modalities" => ["text"], "output_modalities" => ["text"],
          "prompt_text_token_price" => 12_500, "cached_prompt_text_token_price" => 2_000,
          "prompt_image_token_price" => 0, "completion_text_token_price" => 25_000,
          "search_price" => 0, "prompt_text_token_price_long_context" => 25_000,
          "cached_prompt_text_token_price_long_context" => 0,
          "completion_text_token_price_long_context" => 50_000,
          "long_context_threshold" => 200_000
        }
    }
  end

  def store
    transport = lambda do |request|
      @requests << request
      response = @responses.fetch(request.path)
      response.is_a?(FakeResponse) ? response : FakeResponse.new("200", response.to_json)
    end
    factory = lambda do |api_key|
      AiWorkspace::XaiAccountProfileVerifier.new(api_key: api_key,
        transport: transport, clock: -> { @now })
    end
    AiWorkspace::DialogueProviderProfileStore.new(verifier_factory: factory, clock: -> { @now })
  end

  test "verifies server key identity permissions and exact model detail using metadata GETs only" do
    verification = AiWorkspace::XaiAccountProfileVerifier.new(
      api_key: ENV.fetch("XAI_API_KEY"),
      transport: lambda { |request|
        @requests << request
        response = @responses.fetch(request.path)
      response.is_a?(FakeResponse) ? response : FakeResponse.new("200", response.to_json)
      }, clock: -> { @now }).verify!

    assert_equal ["/v1/api-key", "/v1/me", "/v1/language-models/grok-4.3"], @requests.map(&:path)
    assert @requests.all? { |request| request.method == "GET" && request.body.nil? }
    assert @requests.all? { |request| request["Authorization"] == "Bearer xai-test-key-never-real" }
    assert_equal "key-123", verification.provider_api_key_id
    assert_equal "team-123", verification.provider_team_id
    assert_equal "zdr", verification.zdr_status
    assert_equal "grok-4.3", verification.model_catalog_id
    assert_equal 12_500, verification.model_pricing.fetch("prompt_text_token_price")
    refute JSON.generate(verification.to_h).include?("xai-test-key-never-real")
    refute JSON.generate(verification.to_h).include?("redacted_api_key")
  end

  test "explicit store writes immutable metadata only and never grants spend or send" do
    result = nil
    assert_difference "AiDialogueProviderProfile.count", 1 do
      result = store.verify_server_account!(confirmed: true)
    end
    assert_equal :test_fixture, result[:status]
    refute result[:provider_identity_verified]
    refute result[:model_access_verified]
    refute result[:pricing_verified]
    refute result[:tokenization_verified]
    refute result[:account_cap_verified]
    refute result[:privacy_terms_verified]
    refute result[:paid_authorized]
    refute result[:send_authorized]

    row = AiDialogueProviderProfile.find(result.fetch(:profile_id))
    assert row.readonly?
    assert row.integrity_valid?
    assert_equal "test_fixture", row.verification_origin
    assert_equal "zdr", row.zdr_status
    refute row.paid_authorized?
    refute row.send_authorized?
    refute row.tokenization_verified?
    refute row.account_cap_verified?
    refute row.privacy_terms_verified?
    refute row.attributes.values.any? { |value| value.to_s.include?("xai-test-key-never-real") }
    assert_raises(ActiveRecord::ReadOnlyRecord) { row.update!(zdr_status: "no_zdr") }
    assert_equal :test_fixture, store.observe_current[:status]
    refute AiWorkspace::Gateway.configured?
    assert_raises(AiWorkspace::Gateway::ProviderUnavailable) { AiWorkspace::Gateway.generate!(nil) }
  end

  test "configured-model-only key passes without widening ACL and persisted scope remains integrity-bound" do
    exact = ["api-key:model:grok-4.3", "api-key:endpoint:*"]
    @responses["/v1/api-key"]["acls"] = exact
    result = nil
    assert_difference "AiDialogueProviderProfile.count", 1 do
      result = store.verify_server_account!(confirmed: true)
    end
    assert_equal :test_fixture, result[:status]
    row = AiDialogueProviderProfile.find(result.fetch(:profile_id))
    assert_equal exact.sort, row.api_key_acls
    assert row.integrity_valid?
    refute row.paid_authorized?
    refute result[:model_access_verified]
    assert_equal :test_fixture, store.observe_current[:status]
    AiDialogueProviderProfile.where(id: row.id).update_all(
      api_key_acls: ["api-key:model:*", "api-key:endpoint:*"])
    assert_equal :integrity_failed, store.observe_current[:status]
  end

  test "rejects other models lookalikes absent endpoints and guessed endpoint ACLs" do
    [
      ["api-key:model:grok-4.5", "api-key:endpoint:*"],
      ["api-key:model:grok-4.30", "api-key:endpoint:*"],
      ["api-key:model:grok-4.3-latest", "api-key:endpoint:*"],
      ["api-key:model:grok-4.3"],
      ["api-key:model:grok-4.3", "api-key:endpoint:responses"]
    ].each do |acls|
      @responses["/v1/api-key"]["acls"] = acls
      assert_no_difference "AiDialogueProviderProfile.count" do
        result = store.verify_server_account!(confirmed: true)
        assert_equal :verification_failed, result[:status]
        assert_equal :insufficient_permissions, result[:reason]
        refute result[:paid_authorized]
      end
    end
    refute AiWorkspace::XaiAccountProfileVerifier.permitted_acls?(nil)
    refute AiWorkspace::XaiAccountProfileVerifier.permitted_acls?(["api-key:model:grok-4.3", "api-key:endpoint:*", ""])
  end

  test "rejects malformed credentials before any HTTP request" do
    assert_raises(AiWorkspace::XaiAccountProfileVerifier::VerificationFailed) do
      AiWorkspace::XaiAccountProfileVerifier.new(api_key: "not-a-provider-key",
        transport: ->(_request) { flunk "invalid key must not make a request" }).verify!
    end
    assert_empty @requests
  end

  test "an injected verifier cannot create a live profile outside the test environment" do
    result = nil
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      result = store.verify_server_account!(confirmed: true)
    end
    assert_equal :test_fixture, result[:status]
    refute result[:provider_identity_verified]
  end

  test "a database change cannot promote a test fixture to a live profile" do
    result = store.verify_server_account!(confirmed: true)
    row = AiDialogueProviderProfile.find(result.fetch(:profile_id))
    assert row.integrity_valid?
    AiDialogueProviderProfile.where(id: row.id).update_all(verification_origin: "live_api")
    observed = store.observe_current
    assert_equal :integrity_failed, observed[:status]
    refute observed[:provider_identity_verified]
    refute observed[:paid_authorized]
  end

  test "a database change to model pricing invalidates the provider profile fingerprint" do
    result = store.verify_server_account!(confirmed: true)
    row = AiDialogueProviderProfile.find(result.fetch(:profile_id))
    altered = row.model_pricing.merge("prompt_text_token_price" => 1)
    AiDialogueProviderProfile.where(id: row.id).update_all(model_pricing: altered)
    observed = store.observe_current
    assert_equal :integrity_failed, observed[:status]
    refute observed[:pricing_verified]
    refute observed[:paid_authorized]
  end

  test "requires explicit operator confirmation and never calls provider without server key" do
    service = store
    assert_no_difference "AiDialogueProviderProfile.count" do
      assert_raises(AiWorkspace::Errors::InvalidSelection) { service.verify_server_account!(confirmed: false) }
      ENV.delete("XAI_API_KEY")
      result = service.verify_server_account!(confirmed: true)
      assert_equal :credential_missing, result[:status]
    end
    assert_empty @requests
  end

  test "rejects blocked key, mismatched identity, insufficient ACL and missing model without persistence" do
    cases = [
      [:account_blocked, -> { @responses["/v1/api-key"]["api_key_disabled"] = true }],
      [:account_mismatch, -> { @responses["/v1/me"]["team_id"] = "other-team" }],
      [:insufficient_permissions, -> { @responses["/v1/api-key"]["acls"] = ["api-key:model:*"] }],
      [:model_unavailable, -> { @responses["/v1/language-models/grok-4.3"] = FakeResponse.new("404", "{}") }]
    ]
    cases.each do |reason, mutate|
      @responses = valid_responses
      mutate.call
      result = nil
      assert_no_difference "AiDialogueProviderProfile.count" do
        result = store.verify_server_account!(confirmed: true)
      end
      assert_equal :verification_failed, result[:status]
      assert_equal reason, result[:reason]
    end
  end

  test "expires evidence and invalidates it after server credential rotation" do
    service = store
    result = service.verify_server_account!(confirmed: true)
    assert_equal :test_fixture, result[:status]
    @now += 6.minutes
    assert_equal :expired, service.observe_current[:status]
    @now -= 5.minutes
    ENV["XAI_API_KEY"] = "xai-rotated-test-key-never-real"
    assert_equal :not_verified, service.observe_current[:status]
  end
end
