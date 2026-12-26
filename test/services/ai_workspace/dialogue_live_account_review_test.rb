# frozen_string_literal: true

require "test_helper"
require "minitest/mock"

class DialogueLiveAccountReviewTest < ActiveSupport::TestCase
  Review = AiWorkspace::DialogueLiveAccountReview

  def profile
    {status: :verified, provider_identity_verified: true, model_access_verified: true,
      profile_id: 10, profile_fingerprint: "a" * 64, zdr_status: "zdr"}
  end

  def observation
    {status: :observed, profile_fingerprint: profile[:profile_fingerprint], observed_at: Time.current.iso8601,
      effective_postpaid_hard_limit_cents: 0, effective_postpaid_soft_limit_cents: 0,
      invoice_effective_postpaid_limit_cents: 0, prepaid_total_reported_cents: -100,
      invoice_prepaid_credits_used_cents: 15}
  end

  def review(billing: observation, before: profile, after: before, ceiling: 0, confirmed: true)
    queue = [before, after]
    store = Object.new
    store.define_singleton_method(:observe_current) { queue.shift }
    observer = Object.new
    observer.define_singleton_method(:observe_team_billing!) do |confirmed:|
      raise "unexpected billing read" unless confirmed && billing
      billing
    end
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      AiWorkspace::DialogueProviderProfileStore.stub(:new, store) do
        AiWorkspace::XaiTeamBillingObserver.stub(:new, observer) do
          Review.new.observe!(confirmed: confirmed, postpaid_ceiling_cents: ceiling)
        end
      end
    end
  end

  test "postpaid zero and ZDR never authorize prepaid spending or guarantee region" do
    report = review
    assert_equal :observed, report[:status]
    assert_equal :within_threshold, report[:postpaid_comparison]
    assert_equal :zero_retention_reported, report[:retention]
    assert_equal :nonzero, report[:prepaid_balance_reported]
    assert report[:prepaid_usage_reported]
    assert_equal :unknown, report[:auto_topup]
    %i[all_in_ceiling_verified processing_region_verified privacy_terms_verified paid_authorized send_authorized].each do |key|
      assert_equal false, report.fetch(key)
    end
    refute_includes report.inspect, profile[:profile_fingerprint]
  end

  test "either invoice or hard limit can exceed the comparison threshold" do
    %i[invoice_effective_postpaid_limit_cents effective_postpaid_hard_limit_cents].each do |field|
      data = observation.merge(field => 101)
      assert_equal :above_threshold, review(billing: data, ceiling: 100)[:postpaid_comparison]
      assert_equal :within_threshold, review(billing: data, ceiling: 101)[:postpaid_comparison]
    end
    assert_equal :invalid_limits, review(billing: observation.merge(effective_postpaid_soft_limit_cents: 1))[:status]
    assert_equal :incomplete_billing, review(billing: observation.except(:invoice_effective_postpaid_limit_cents))[:status]
  end

  test "missing management key retains only current privacy observation" do
    report = review(before: profile.merge(zdr_status: "no_zdr"),
      billing: {status: :unavailable, reason: :management_credential_missing})
    assert_equal :no_zdr_reported, report[:retention]
    assert_equal :management_credential_missing, report[:reason]
    refute report.key?(:postpaid_comparison)
    assert_equal :unknown, Review.retention(profile.merge(zdr_status: nil))
    assert_equal :unknown, Review.retention(profile.merge(status: :expired))
  end

  test "rejects profile drift and simulated billing" do
    assert_equal :profile_changed, review(after: profile.merge(profile_id: 11))[:status]
    assert_equal :profile_changed, review(billing: observation.merge(profile_fingerprint: "b" * 64))[:status]
    assert_equal :untrusted_transport, review(billing: observation.merge(status: :fixture_observed))[:reason]
  end

  test "confirmation range environment and profile checked before management API" do
    assert_raises(AiWorkspace::Errors::Unauthorized) { Review.new.observe!(confirmed: true, postpaid_ceiling_cents: 0) }
    assert_raises(AiWorkspace::Errors::Unauthorized) { review(confirmed: false, billing: nil) }
    [-1, 0.1, "0", nil].each do |amount|
      assert_raises(AiWorkspace::Errors::InvalidSelection) { review(ceiling: amount, billing: nil) }
    end
    assert_equal :profile_unavailable, review(before: profile.merge(status: :expired), billing: nil)[:status]
  end

  test "dispatch distinguishes retention from terms and region without a billing call" do
    wire = AiWorkspace::DialogueLiveRequestBinding::Prepared.new(body: "{}", binding: {}, metadata: {},
      scope: {provider_profile_fingerprint: profile[:profile_fingerprint]}, script: nil, source_message_id: 1)
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      %w[zdr no_zdr].each do |status|
        store = Struct.new(:observe_current).new(profile.merge(zdr_status: status))
        AiWorkspace::DialogueProviderProfileStore.stub(:new, store) do
          error = assert_raises(AiWorkspace::DialogueLiveDispatchAdmission::Blocked) do
            AiWorkspace::DialogueLiveDispatchAdmission.new.verify!(prepared: wire)
          end
          assert_equal(status == "no_zdr", error.missing.include?(:zero_retention_not_enabled))
          %i[account_billing_and_cap prepaid_auto_topup_unverified processing_region_unverified
            privacy_terms_unverified exact_tokenization_and_framing effective_pricing_and_fees].each do |reason|
            assert_includes error.missing, reason
          end
        end
      end
    end
  end
end
