# frozen_string_literal: true

module AiWorkspace
  # Explicit operator action for a server-held XAI_API_KEY. No controller,
  # job, boot hook, inference, billing call, or credential persistence.
  class DialogueProviderProfileStore
    VERIFICATION_TTL = 5.minutes

    def initialize(verifier_factory: nil, clock: -> { Time.current.utc })
      @clock = clock
      @live_verifier = verifier_factory.nil?
      @verifier_factory = verifier_factory || ->(api_key) {
        XaiAccountProfileVerifier.new(api_key: api_key, clock: @clock)
      }
    end

    def verify_server_account!(confirmed:)
      raise Errors::InvalidSelection unless confirmed.equal?(true)
      api_key = ENV["XAI_API_KEY"].to_s
      return snapshot(nil, :credential_missing) if api_key.empty?

      verification = @verifier_factory.call(api_key).verify!
      origin = @live_verifier && !Rails.env.test? ? "live_api" : "test_fixture"
      expires_at = verification.verified_at + VERIFICATION_TTL
      profile_fingerprint = XaiAccountProfileVerifier.profile_fingerprint_for(
        provider: "xai", model: XaiAccountProfileVerifier::MODEL, verification_origin: origin,
        credential_fingerprint: verification.credential_fingerprint,
        provider_api_key_id: verification.provider_api_key_id,
        provider_user_id: verification.provider_user_id, provider_team_id: verification.provider_team_id,
        zdr_status: verification.zdr_status, api_key_acls: verification.api_key_acls,
        model_catalog_fingerprint: verification.model_catalog_fingerprint,
        verified_at: verification.verified_at, expires_at: expires_at
      )
      profile = AiDialogueProviderProfile.create!(
        provider: "xai", model: XaiAccountProfileVerifier::MODEL,
        verification_origin: origin,
        credential_fingerprint: verification.credential_fingerprint,
        provider_api_key_id: verification.provider_api_key_id,
        provider_user_id: verification.provider_user_id,
        provider_team_id: verification.provider_team_id,
        zdr_status: verification.zdr_status, api_key_acls: verification.api_key_acls,
        model_catalog_id: verification.model_catalog_id, model_aliases: verification.model_aliases,
        model_fingerprint: verification.model_fingerprint,
        model_input_modalities: verification.model_input_modalities,
        model_output_modalities: verification.model_output_modalities,
        model_pricing: verification.model_pricing,
        model_catalog_fingerprint: verification.model_catalog_fingerprint,
        profile_fingerprint: profile_fingerprint,
        verified_at: verification.verified_at, expires_at: expires_at
      )
      snapshot(profile, origin == "live_api" ? :verified : :test_fixture)
    rescue XaiAccountProfileVerifier::VerificationFailed => error
      snapshot(nil, :verification_failed, reason: error.reason)
    end

    # Rebind the latest server evidence to the key currently in the process.
    # A rotated/missing key, expired profile, or test fixture is never current.
    def observe_current
      api_key = ENV["XAI_API_KEY"].to_s
      return snapshot(nil, :credential_missing) if api_key.empty?
      fingerprint = XaiAccountProfileVerifier.credential_fingerprint(api_key)
      profile = AiDialogueProviderProfile.where(credential_fingerprint: fingerprint).order(id: :desc).first
      return snapshot(nil, :not_verified) unless profile
      return snapshot(profile, :integrity_failed) unless profile.integrity_valid?
      return snapshot(profile, :expired) unless profile.expires_at > @clock.call.utc
      return snapshot(profile, :test_fixture) unless profile.verification_origin == "live_api"
      snapshot(profile, :verified)
    rescue XaiAccountProfileVerifier::VerificationFailed
      snapshot(nil, :credential_invalid)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      snapshot(nil, :unavailable)
    end

    private

    def snapshot(profile, status, reason: nil)
      verified = status == :verified
      {
        status: status, reason: reason, profile_id: profile&.id,
        profile_fingerprint: profile&.profile_fingerprint,
        model_catalog_id: profile&.model_catalog_id, zdr_status: profile&.zdr_status,
        provider_identity_verified: verified, model_access_verified: verified,
        pricing_catalog_observed: verified, pricing_verified: false,
        tokenization_verified: false, account_cap_verified: false,
        privacy_terms_verified: false, paid_authorized: false, send_authorized: false
      }.freeze
    end
  end
end
