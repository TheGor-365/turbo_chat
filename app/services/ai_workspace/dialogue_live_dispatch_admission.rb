# frozen_string_literal: true

module AiWorkspace
  # P1-B2a. The current xAI metadata profile verifies model/key identity
  # only. A public/list price, byte proxy, consent to a local hold, or
  # store:false is not a verified exact quote, billing cap or data agreement.
  # Keep production admission fail-closed until independently sourced,
  # exact-request and account-bound evidence is implemented. No env or
  # caller-supplied boolean can substitute for these gates.
  class DialogueLiveDispatchAdmission
    class Blocked < StandardError
      attr_reader :missing

      def initialize(missing)
        super("Live Dialogue paid admission is unavailable.")
        @missing = missing.freeze
      end
    end

    # Account-wide prerequisites are intentionally shared by the early
    # worker gate and exact-wire admission. Do not allocate a new hold
    # while these independently verified prerequisites do not exist.
    UNVERIFIED_ACCOUNT_GATES = %i[prepaid_auto_topup_unverified processing_region_unverified
      privacy_terms_unverified account_billing_and_cap exact_tokenization_and_framing
      effective_pricing_and_fees privacy_retention_and_region].freeze

    def verify_preclaim!
      raise Errors::Unauthorized unless Rails.env.production?
      raise Blocked.new(UNVERIFIED_ACCOUNT_GATES)
    end

    def verify!(prepared:)
      raise Errors::InvalidSelection unless Rails.env.production? &&
        prepared.instance_of?(DialogueLiveRequestBinding::Prepared)
      profile = DialogueProviderProfileStore.new.observe_current
      missing = []
      unless profile[:status] == :verified &&
          profile[:profile_fingerprint] == prepared.scope.fetch(:provider_profile_fingerprint) &&
          profile[:provider_identity_verified] && profile[:model_access_verified]
        missing << :provider_identity_or_model_access
      else
        price = DialogueLivePriceReview.new.observe(prepared: prepared)
        missing << price.fetch(:status) unless price[:status] == :catalog_matches
        case DialogueLiveAccountReview.retention(profile)
        when :unknown then missing << :retention_status_unknown
        when :no_zdr_reported then missing << :zero_retention_not_enabled
        end
      end
      # No exact Responses framing / total fee proof or verified provider
      # account cap and applicable privacy contract currently exists. Even
      # a catalog observed flag must not waive these independent gates.
      missing.concat(UNVERIFIED_ACCOUNT_GATES)
      raise Blocked.new(missing)
    end
  end
end
