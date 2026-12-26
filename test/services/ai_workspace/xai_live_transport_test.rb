# frozen_string_literal: true

require "test_helper"

class XaiLiveTransportTest < ActiveSupport::TestCase
  Provider = AiWorkspace::Providers::XaiResponses
  Response = Struct.new(:code, :content_length, :chunks, :encoding) do
    def [](name)
      encoding if name == "Content-Encoding"
    end

    def read_body(&block)
      chunks.each(&block)
    end
  end

  setup do
    @provider = Provider.new(api_key: "xai-test-only-key")
  end

  test "connection verifies host and peer without proxy or retries" do
    http = @provider.send(:live_connection)
    assert_equal "api.x.ai", http.address
    assert_equal 443, http.port
    assert http.use_ssl?
    assert http.verify_hostname
    assert_equal OpenSSL::SSL::VERIFY_PEER, http.verify_mode
    refute http.proxy?
    assert_equal 0, http.max_retries
  end

  test "rejects overflow before appending the offending chunk" do
    body = String.new
    first = "a" * Provider::MAX_RESPONSE_BYTES
    assert_raises(Provider::ProviderUnavailable) do
      @provider.send(:read_live_body, Response.new("200", nil, [first, "b"]), body)
    end
    assert_equal first, body
  end

  test "redirects compression oversized declarations and truncation fail closed" do
    [Response.new("302", nil, []), Response.new("200", nil, [], "gzip"),
      Response.new("200", Provider::MAX_RESPONSE_BYTES + 1, []),
      Response.new("200", 3, ["{}"])].each do |response|
      assert_raises(Provider::ProviderUnavailable) do
        @provider.send(:read_live_body, response, String.new)
      end
    end
  end

  test "accepts split JSON and rejects duplicate nested cost" do
    body = String.new
    @provider.send(:read_live_body, Response.new("200", 2, ["{", "}"]), body)
    assert_equal({}, @provider.send(:parse_live_body, body))
    assert_raises(JSON::ParserError) do
      @provider.send(:parse_live_body, '{"usage":{"cost_in_usd_ticks":4,"cost_in_usd_ticks":0}}')
    end
  end

  test "exchange evidence binds usage output identity and native response bytes" do
    result = sample_result
    proof = signed_proof(result)
    assert matches?(result, proof)
    {cost_in_usd_ticks: 0, input_tokens: 8, output_tokens: 9, text: "changed", model: "other",
      request_metadata: result.request_metadata.merge(provider_response_id_hmac: "f" * 64)}.each do |field, value|
      altered = result.dup
      altered[field] = value
      refute matches?(altered, proof), field.to_s
    end
    %i[peer_sha256 body_hmac mac].each do |field|
      refute matches?(result, proof.merge(field => "f" * 64))
    end
  end

  test "exchange cannot move to another request reservation profile or key" do
    result = sample_result
    proof = signed_proof(result)
    refute matches?(result, proof, prepared(request: "f" * 64))
    refute matches?(result, proof, prepared(reservation: 2))
    refute matches?(result, proof, prepared(profile: "f" * 64))
    refute matches?(result, proof, prepared, "xai-other-test-key")
  end

  test "bare HTTP label and injected transport cannot verify" do
    result = sample_result
    refute Provider.live_evidence_valid?(prepared: prepared, result: result)
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      AiWorkspace::DialoguePaidRequestBinding.observe_live_response!(prepared: prepared, result: result)
    end
    result.request_metadata = result.request_metadata.merge(live_response_origin: "fixture_transport",
      tls_evidence: signed_proof(result))
    refute Provider.live_evidence_valid?(prepared: prepared, result: result)
  end

  private

  def prepared(request: "a" * 64, reservation: 1, profile: "b" * 64)
    AiWorkspace::DialogueLiveRequestBinding::Prepared.new(body: "{}", script: nil, source_message_id: 1,
      scope: {provider_profile_fingerprint: profile}, binding: {request_hmac: request},
      metadata: {reservation_id: reservation, request_hmac: request})
  end

  def sample_result
    Provider::Result.new(text: "example", model: Provider::MODEL, input_tokens: 3, output_tokens: 2,
      cost_in_usd_ticks: 5, request_metadata: {live_response_origin: "http_observed",
        provider_response_id_hmac: "c" * 64})
  end

  def signed_proof(result)
    proof = {peer_sha256: "d" * 64, body_hmac: "e" * 64}
    proof.merge(mac: Provider.send(:exchange_mac, prepared, result, proof, "xai-test-only-key"))
  end

  def matches?(result, proof, wire = prepared, key = "xai-test-only-key")
    Provider.send(:exchange_matches?, wire, result, proof, key)
  end
end
