# frozen_string_literal: true

module AiWorkspace
  # Operator diagnostics only. Never pass a management key to web or worker.
  # https://docs.grok.com/console/billing
  # https://docs.grok.com/developers/advanced-api-usage/regions
  class DialogueLiveAccountReview
    def self.retention(profile)
      return :unknown unless profile[:status] == :verified &&
        profile[:provider_identity_verified] && profile[:model_access_verified]
      case profile[:zdr_status]
      when "zdr" then :zero_retention_reported
      when "no_zdr" then :no_zdr_reported
      else :unknown
      end
    end

    # Explicit read-only operator entry point. A comparison threshold is not
    # spending authorization. Never expose profile IDs, keys or raw invoices.
    def observe!(confirmed:, postpaid_ceiling_cents:)
      raise Errors::Unauthorized unless Rails.env.production? && confirmed.equal?(true)
      unless postpaid_ceiling_cents.instance_of?(Integer) &&
          postpaid_ceiling_cents.between?(0, XaiTeamBillingObserver::MAX_CENTS)
        raise Errors::InvalidSelection
      end

      store = DialogueProviderProfileStore.new
      before = store.observe_current
      return report(:profile_unavailable) unless current?(before)
      billing = XaiTeamBillingObserver.new.observe_team_billing!(confirmed: true)
      after = store.observe_current
      unless current?(after) && before[:profile_id] == after[:profile_id] &&
          before[:profile_fingerprint] == after[:profile_fingerprint] && before[:zdr_status] == after[:zdr_status]
        return report(:profile_changed)
      end
      retention = self.class.retention(after)
      unless billing[:status] == :observed
        return report(:billing_unavailable, retention: retention,
          reason: billing[:status] == :unavailable ? billing[:reason] : :untrusted_transport)
      end
      return report(:profile_changed) unless billing[:profile_fingerprint] == after[:profile_fingerprint]

      hard = billing.fetch(:effective_postpaid_hard_limit_cents)
      invoice = billing.fetch(:invoice_effective_postpaid_limit_cents)
      values = [hard, invoice, billing.fetch(:effective_postpaid_soft_limit_cents)]
      return report(:invalid_limits) unless values.all? { |v| v.instance_of?(Integer) && v.between?(0, XaiTeamBillingObserver::MAX_CENTS) }
      return report(:invalid_limits) if values.last > hard
      balance = billing.fetch(:prepaid_total_reported_cents)
      used = billing.fetch(:invoice_prepaid_credits_used_cents)
      return report(:incomplete_billing) unless balance.instance_of?(Integer) && used.instance_of?(Integer) && used >= 0
      report(:observed, retention: retention, observed_at: billing.fetch(:observed_at),
        postpaid_hard_cents: hard, invoice_limit_cents: invoice,
        postpaid_comparison: values.max > postpaid_ceiling_cents ? :above_threshold : :within_threshold,
        prepaid_balance_reported: balance.zero? ? :zero : :nonzero,
        prepaid_usage_reported: used.positive?)
    rescue KeyError
      report(:incomplete_billing)
    end

    private

    def current?(profile)
      profile[:status] == :verified && profile[:provider_identity_verified] && profile[:model_access_verified] &&
        profile[:profile_id].present? && profile[:profile_fingerprint].present?
    end

    def report(status, retention: :unknown, **fields)
      {status: status, retention: retention, auto_topup: :unknown, all_in_ceiling_verified: false,
        processing_region_verified: false, privacy_terms_verified: false, paid_authorized: false,
        send_authorized: false}.merge(fields).freeze
    end
  end
end
