# frozen_string_literal: true

require "test_helper"
require "minitest/mock"

class XaiLiveTransportTest < ActiveSupport::TestCase
  Provider = AiWorkspace::Providers::XaiResponses
  Response = Struct.new(:code, :content_length, :chunks, :encoding) do
    def get_fields(name)
      ["true"] if name == "x-zero-data-retention"
    end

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

  class OfflineConnection
    attr_reader :requests, :response
    attr_accessor :after_request, :peer_cert

    def initialize(raw)
      @requests = []
      @peer_cert = Struct.new(:to_der).new("offline-certificate")
      @response = Response.new("200", raw.bytesize, [raw.byteslice(0, 9), raw.byteslice(9..)])
    end

    def start
      yield self
    end

    def request(request)
      @requests << request
      yield @response
      after_request&.call
    end
  end

  test "native path signs a streamed response and observes it without granting authority" do
    offline_exchange do |wire, connection, profile|
      result = @provider.generate_live_dialogue_wire!(wire)
      assert_equal 1, connection.requests.size
      request = connection.requests.first
      assert_equal wire.body, request.body
      assert_equal "identity", request["Accept-Encoding"]
      assert_equal "/v1/responses", request.path
      assert Provider.live_evidence_valid?(prepared: wire, result: result)
      proof = result.request_metadata.fetch(:tls_evidence)
      assert_equal OpenSSL::Digest::SHA256.hexdigest("offline-certificate"), proof.fetch(:peer_sha256)
      refute_includes result.request_metadata.inspect, "offline-response-id"
      observed = AiWorkspace::DialoguePaidRequestBinding.observe_live_response!(prepared: wire, result: result)
      assert_equal "enabled", observed[:response_retention]
      assert_equal :structure_observed, observed[:status]
      assert_equal 5, observed[:reported_cost_ticks]
      %i[settlement_authorized send_authorized retry_authorized billing_verified paid_authorized].each do |field|
        assert_equal false, observed.fetch(field)
      end
      changed = result.dup
      changed.cost_in_usd_ticks = 0
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        AiWorkspace::DialoguePaidRequestBinding.observe_live_response!(prepared: wire, result: changed)
      end
      profile[:status] = :expired
      refute Provider.live_evidence_valid?(prepared: wire, result: result)
    end
  end

  test "verified overage remains quarantined with actual cost intact" do
    offline_exchange(overage: true) do |wire, connection, _|
      result = @provider.generate_live_dialogue_wire!(wire)
      observed = AiWorkspace::DialoguePaidRequestBinding.observe_live_response!(prepared: wire, result: result)
      assert_equal :quarantine, observed[:status]
      assert_equal :reported_cost_exceeds_reservation, observed[:reason]
      assert_equal wire.binding.fetch(:reserved_ticks) + 1, observed[:reported_cost_ticks]
      refute observed.fetch(:settlement_authorized)
      assert_equal 1, connection.requests.size
    end
  end

  test "profile change during dispatch blocks sealing without a second request" do
    offline_exchange do |wire, connection, profile|
      connection.after_request = -> { profile[:profile_fingerprint] = "f" * 64 }
      error = assert_raises(Provider::ProviderUnavailable) { @provider.generate_live_dialogue_wire!(wire) }
      assert_equal "profile_not_current", error.reason
      refute error.request_not_sent?
      assert_equal 1, connection.requests.size
    end
  end

  test "only one true field confirms retention with the HTTP header parser" do
    [[[], "missing"], [["true"], "enabled"], [["false"], "disabled"], [["True"], "invalid"],
      [["true", "true"], "invalid"], [["true", "false"], "invalid"], [["true, false"], "invalid"]].each do |values, expected|
      response = Net::HTTPOK.new("1.1", "200", "OK")
      values.each { |value| response.add_field("X-Zero-Data-Retention", value) }
      assert_equal expected, @provider.send(:response_retention, response)
    end
  end

  test "negative ambiguous and missing fields remain signed for accounting" do
    [[nil, "missing"], [["false"], "disabled"], [["true", "false"], "invalid"]].each do |fields, expected|
      offline_exchange do |wire, connection, _|
        connection.response.define_singleton_method(:get_fields) { |_name| fields }
        result = @provider.generate_live_dialogue_wire!(wire)
        observed = AiWorkspace::DialoguePaidRequestBinding.observe_live_response!(prepared: wire, result: result)
        assert_equal expected, observed[:response_retention]
        assert_equal 5, observed[:reported_cost_ticks]
        refute observed[:result_access_authorized]
        altered = result.dup
        forged = result.request_metadata.fetch(:tls_evidence).merge(retention: "enabled").freeze
        altered.request_metadata = result.request_metadata.merge(tls_evidence: forged).freeze
        refute Provider.live_evidence_valid?(prepared: wire, result: altered.freeze)
        assert_equal 1, connection.requests.size
      end
    end
  end

  test "unconfirmed profile retention blocks before sending" do
    [nil, "no_zdr"].each do |status|
      offline_exchange do |wire, connection, profile|
        profile[:zdr_status] = status
        error = assert_raises(Provider::ProviderUnavailable) { @provider.generate_live_dialogue_wire!(wire) }
        assert error.request_not_sent?
        assert_empty connection.requests
      end
    end
  end

  test "missing peer certificate prevents request" do
    offline_exchange do |wire, connection, _|
      connection.peer_cert = nil
      error = assert_raises(Provider::ProviderUnavailable) { @provider.generate_live_dialogue_wire!(wire) }
      assert_equal "missing_peer_certificate", error.reason
      assert_empty connection.requests
    end
  end

  private

  def offline_exchange(overage: false)
    previous = ENV["XAI_API_KEY"]
    wire = offline_wire
    profile = {status: :verified, provider_identity_verified: true, model_access_verified: true,
      zdr_status: "zdr", profile_fingerprint: wire.scope.fetch(:provider_profile_fingerprint)}
    store = Struct.new(:observe_current).new(profile)
    text = JSON.generate(version: 1, proposed_action: "ask", risk_flags: [],
      facts: [{id: "ready", state: "unknown", value: nil, source_ref: nil}])
    raw = JSON.generate(id: "offline-response-id", status: "completed", model: Provider::MODEL,
      output: [{type: "message", role: "assistant", content: [{type: "output_text", text: text}]}],
      usage: {input_tokens: 10, output_tokens: 30, cost_in_usd_ticks: overage ? wire.binding.fetch(:reserved_ticks) + 1 : 5})
    connection = OfflineConnection.new(raw)
    @provider.define_singleton_method(:live_connection) { connection }
    ENV["XAI_API_KEY"] = "xai-test-only-key"
    AiWorkspace::DialogueProviderProfileStore.stub(:new, store) { yield wire, connection, profile }
  ensure
    ENV["XAI_API_KEY"] = previous
  end

  def offline_wire
    script = AiWorkspace::DialogueScript.new({"version" => 1, "entry" => "start", "facts" => ["ready"],
      "steps" => [{"id" => "start", "kind" => "ask", "fact" => "ready", "question" => "Ready?", "next" => "done"},
        {"id" => "done", "kind" => "complete", "requires" => {"ready" => true}}]})
    body = JSON.generate(model: Provider::MODEL, store: false, tools: [], max_output_tokens: 800,
      reasoning: {effort: "none"}, input: [{role: "system", content: AiWorkspace::DialogueLiveRequestBinding::SYSTEM},
        {role: "user", content: JSON.generate(source_ref: "M1", fact_ids: ["ready"], source_text: "Hello")}])
    scope = {actor_id: 1, room_id: 2, policy_id: 3, policy_revision: 1, activation_event_id: 4,
      run_id: 5, sequence: 1, attempt_fingerprint: "a" * 64, evidence_fingerprint: "b" * 64,
      owner_grant_fingerprint: "c" * 64, provider_profile_fingerprint: "d" * 64}
    binding = AiWorkspace::DialoguePaidRequestBinding.build!(body: body, **scope)
    AiWorkspace::DialogueLiveRequestBinding::Prepared.new(body: body, scope: scope, binding: binding,
      metadata: {reservation_id: 6, request_hmac: binding.fetch(:request_hmac)}, script: script, source_message_id: 1)
  end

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
    proof = {peer_sha256: "d" * 64, body_hmac: "e" * 64, retention: "enabled"}
    proof.merge(mac: Provider.send(:exchange_mac, prepared, result, proof, "xai-test-only-key"))
  end

  def matches?(result, proof, wire = prepared, key = "xai-test-only-key")
    Provider.send(:exchange_matches?, wire, result, proof, key)
  end
end
