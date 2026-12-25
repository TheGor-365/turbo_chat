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
end
