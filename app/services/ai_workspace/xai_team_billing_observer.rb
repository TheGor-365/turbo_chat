# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"
require "timeout"

module AiWorkspace
  # Explicit operator-only diagnostic for the existing inference team's
  # financial configuration. Never invoke from web, worker, or boot.
  # A management key is separate from the inference key; keep it only
  # in the approved short-lived operator process, never the app's web
  # or worker environment. The GETs do not mutate spending or top up.
  #
  # https://docs.grok.com/developers/rest-api-reference/management/billing
  # Postpaid limits do not cap prepaid credits; neither a snapshot nor an
  # HTTP-success response proves a hard all-in cap or per-request settlement.
  class XaiTeamBillingObserver
    HOST = "management-api.x.ai"
    MANAGEMENT_KEY_ENV = "XAI_MANAGEMENT_API_KEY"
    TEAM_ID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
    RESPONSE_MAX_BYTES = 262_144
    MAX_CENTS = 9_000_000_000_000_000
    OBSERVATION_MAX_AGE_SECONDS = 40

    class ObservationFailed < StandardError
      attr_reader :reason

      def initialize(reason)
        super("xAI team billing observation unavailable.")
        @reason = reason
      end
    end

    # Never accept an ambiguous duplicate JSON field as a financial fact.
    class UniqueFields < Hash
      def []=(key, value)
        raise JSON::ParserError, "duplicate field" if key?(key)
        super
      end
    end
    private_constant :UniqueFields

    def initialize(transport: nil, clock: -> { Time.current.utc })
      @transport = transport
      @clock = clock
    end

    def observe_team_billing!(confirmed:, postpaid_ceiling_cents: nil)
      raise Errors::Unauthorized unless Rails.env.production? && confirmed.equal?(true)
      return read_team_billing!(confirmed: confirmed) if postpaid_ceiling_cents.nil?

      DialogueLiveAccountReview.new.compare!(postpaid_ceiling_cents: postpaid_ceiling_cents) do
        read_team_billing!(confirmed: confirmed)
      end
    end

    private

    def read_team_billing!(confirmed:)
      raise Errors::Unauthorized unless Rails.env.production? && confirmed.equal?(true)
      started = @clock.call.utc
      inference_key = ENV["XAI_API_KEY"].to_s.dup.freeze
      management_key = ENV[MANAGEMENT_KEY_ENV].to_s.dup.freeze
      invalid!(:management_credential_missing) if management_key.empty?
      invalid!(:invalid_management_credential) unless management_key.bytesize.between?(12, 512) &&
        management_key.match?(/\A[\x21-\x7e]+\z/) && management_key != inference_key
      profile = current_profile!(inference_key)
      team = profile.provider_team_id
      invalid!(:invalid_team_identity) unless team.is_a?(String) && TEAM_ID.match?(team)

      limits = get_json("/v1/billing/teams/#{team}/postpaid/spending-limits", management_key).fetch("spendingLimits")
      invalid!(:invalid_response) unless limits.is_a?(Hash)
      effective_hard = cents!(limits.fetch("effectiveHardSl"), signed: false)
      effective_soft = cents!(limits.fetch("effectiveSl"), signed: false)
      invalid!(:invalid_response) unless effective_soft <= effective_hard
      still_current!(profile, inference_key, management_key, started)

      balance = get_json("/v1/billing/teams/#{team}/prepaid/balance", management_key)
      # The example represents purchased credits with negative val. Keep
      # the signed provider value; do not infer available credit or top-up policy.
      prepaid_total = cents!(balance.fetch("total"), signed: true)
      changes = balance["changes"]
      invalid!(:invalid_response) unless changes.is_a?(Array) && changes.all? { |change|
        change.is_a?(Hash) && (!change.key?("teamId") || change["teamId"] == team)
      }
      still_current!(profile, inference_key, management_key, started)

      # Invoice preview adds the current cycle's prepaid-credit accounting
      # and effective postpaid limit. It does not expose the separate
      # console auto-top-up configuration, so this remains diagnostic only.
      invoice_payload = get_json("/v1/billing/teams/#{team}/postpaid/invoice/preview", management_key)
      invoice = invoice_payload.fetch("coreInvoice")
      invalid!(:invalid_response) unless invoice.is_a?(Hash)
      invoice_prepaid = cents!(invoice.fetch("prepaidCredits"), signed: true)
      invoice_prepaid_used = cents!(invoice.fetch("prepaidCreditsUsed"), signed: false)
      invoice_limit = cents_string!(invoice_payload.fetch("effectiveSpendingLimit"), signed: false)
      cycle = invoice_payload.fetch("billingCycle")
      invalid!(:invalid_response) unless cycle.is_a?(Hash) &&
        cycle.fetch("year").instance_of?(Integer) && cycle.fetch("year").between?(2000, 2100) &&
        cycle.fetch("month").instance_of?(Integer) && cycle.fetch("month").between?(1, 12)
      observed = still_current!(profile, inference_key, management_key, started)

      snapshot(@transport ? :fixture_observed : :observed,
        profile_fingerprint: profile.profile_fingerprint.dup.freeze,
        observed_at: observed.iso8601(6).freeze, currency: "USD",
        effective_postpaid_hard_limit_cents: effective_hard,
        effective_postpaid_soft_limit_cents: effective_soft,
        prepaid_total_reported_cents: prepaid_total,
        invoice_prepaid_credits_reported_cents: invoice_prepaid,
        invoice_prepaid_credits_used_cents: invoice_prepaid_used,
        invoice_effective_postpaid_limit_cents: invoice_limit,
        invoice_billing_cycle_year: cycle.fetch("year"),
        invoice_billing_cycle_month: cycle.fetch("month"))
    rescue ObservationFailed => error
      snapshot(:unavailable, reason: error.reason)
    rescue XaiAccountProfileVerifier::VerificationFailed
      snapshot(:unavailable, reason: :inference_credential_invalid)
    rescue JSON::ParserError, EncodingError, ArgumentError, TypeError, KeyError
      snapshot(:unavailable, reason: :invalid_response)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      snapshot(:unavailable, reason: :profile_unavailable)
    rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, Timeout::Error,
        SocketError, OpenSSL::SSL::SSLError, SystemCallError, IOError,
        Net::HTTPBadResponse, Net::ProtocolError
      snapshot(:unavailable, reason: :provider_unavailable)
    end

    private

    def current_profile!(inference_key)
      fingerprint = XaiAccountProfileVerifier.credential_fingerprint(inference_key)
      observation = DialogueProviderProfileStore.new(clock: @clock).observe_current
      invalid!(:profile_not_current) unless observation[:status] == :verified &&
        observation[:provider_identity_verified] && observation[:model_access_verified]
      profile = AiDialogueProviderProfile.find_by(id: observation[:profile_id],
        verification_origin: "live_api", credential_fingerprint: fingerprint)
      invalid!(:profile_not_current) unless profile&.integrity_valid? &&
        profile.profile_fingerprint == observation[:profile_fingerprint] &&
        profile.expires_at > @clock.call.utc
      profile
    end

    def still_current!(original, inference_key, management_key, started)
      now = @clock.call.utc
      invalid!(:profile_changed) unless now >= started && now - started <= OBSERVATION_MAX_AGE_SECONDS &&
        ENV["XAI_API_KEY"].to_s == inference_key && ENV[MANAGEMENT_KEY_ENV].to_s == management_key
      current = current_profile!(inference_key)
      invalid!(:profile_changed) unless current.id == original.id &&
        current.profile_fingerprint == original.profile_fingerprint
      now
    end

    def cents!(value, signed:)
      invalid!(:invalid_response) unless value.is_a?(Hash) && value.keys == ["val"]
      cents_string!(value["val"], signed: signed)
    end

    def cents_string!(raw, signed:)
      pattern = signed ? /\A(?:0|-?[1-9][0-9]{0,15})\z/ : /\A(?:0|[1-9][0-9]{0,15})\z/
      invalid!(:invalid_response) unless raw.is_a?(String) && pattern.match?(raw)
      amount = Integer(raw, 10)
      invalid!(:invalid_response) unless amount.abs <= MAX_CENTS
      amount
    end

    def get_json(path, management_key)
      request = Net::HTTP::Get.new(path)
      request["Authorization"] = "Bearer #{management_key}"
      request["Accept"] = "application/json"
      request["Accept-Encoding"] = "identity"
      body = if @transport
        response = @transport.call(request)
        invalid!(:provider_rejected) unless response.respond_to?(:code) && response.code.to_s == "200"
        response.body
      else
        perform_get(request)
      end
      invalid!(:invalid_response) unless body.is_a?(String) && body.bytesize.between?(1, RESPONSE_MAX_BYTES)
      utf8 = body.dup.force_encoding(Encoding::UTF_8)
      invalid!(:invalid_response) unless utf8.valid_encoding?
      parsed = JSON.parse(utf8, max_nesting: 16, allow_nan: false, object_class: UniqueFields)
      invalid!(:invalid_response) unless parsed.is_a?(Hash)
      parsed
    end

    def perform_get(request)
      # Fixed host, no proxy, no redirect following or automatic retries.
      # Stream and bound bytes before parsing; enforce a total time limit.
      http = Net::HTTP.new(HOST, 443, nil)
      http.use_ssl = true
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.verify_hostname = true
      http.open_timeout = 5
      http.read_timeout = 5
      http.write_timeout = 5
      http.max_retries = 0
      body = String.new(encoding: Encoding::BINARY)
      Timeout.timeout(15) do
        http.start do |client|
          client.request(request) do |response|
            invalid!(:provider_rejected) unless response.code == "200"
            invalid!(:invalid_response) unless [nil, "identity"].include?(response["content-encoding"])
            response.read_body do |chunk|
              invalid!(:invalid_response) if body.bytesize + chunk.bytesize > RESPONSE_MAX_BYTES
              body << chunk
            end
          end
        end
      end
      body
    end

    def invalid!(reason)
      raise ObservationFailed, reason
    end

    def snapshot(status, **fields)
      {status: status, account_cap_verified: false, prepaid_auto_topup_verified: false,
        exact_quote_verified: false, per_request_billing_verified: false, settlement_authorized: false,
        paid_authorized: false, send_authorized: false}.merge(fields).freeze
    end
  end
end
