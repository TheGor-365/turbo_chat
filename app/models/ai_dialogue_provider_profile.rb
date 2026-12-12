# frozen_string_literal: true

# Immutable, server-owned evidence about one xAI API key and its model access.
# This row is not a balance, billing cap, tokenizer proof, or paid capability.
class AiDialogueProviderProfile < ApplicationRecord
  PROVIDERS = %w[xai].freeze
  MODELS = %w[grok-4.3].freeze
  ORIGINS = %w[live_api test_fixture].freeze
  ZDR_STATUSES = %w[zdr no_zdr].freeze
  SHA = /\A[0-9a-f]{64}\z/

  validates :provider, inclusion: {in: PROVIDERS}
  validates :model, inclusion: {in: MODELS}
  validates :verification_origin, inclusion: {in: ORIGINS}
  validates :zdr_status, inclusion: {in: ZDR_STATUSES}
  validates :credential_fingerprint, :model_catalog_fingerprint, :profile_fingerprint,
    format: {with: SHA}
  validates :provider_api_key_id, :provider_user_id, :provider_team_id,
    :model_catalog_id, :model_fingerprint, presence: true, length: {maximum: 128}
  validates :profile_fingerprint, uniqueness: true
  validates :verified_at, :expires_at, presence: true
  validate :snapshot_shapes
  validate :expiry_follows_verification

  def readonly?
    persisted? || super
  end

  def integrity_valid?
    return false unless AiWorkspace::XaiAccountProfileVerifier.permitted_acls?(api_key_acls)

    catalog_fingerprint = AiWorkspace::XaiAccountProfileVerifier.model_catalog_fingerprint_for(
      model_catalog_id: model_catalog_id, model_aliases: model_aliases,
      model_fingerprint: model_fingerprint, model_input_modalities: model_input_modalities,
      model_output_modalities: model_output_modalities, model_pricing: model_pricing
    )
    return false unless ActiveSupport::SecurityUtils.secure_compare(catalog_fingerprint, model_catalog_fingerprint)

    expected = AiWorkspace::XaiAccountProfileVerifier.profile_fingerprint_for(
      provider: provider, model: model, verification_origin: verification_origin,
      credential_fingerprint: credential_fingerprint, provider_api_key_id: provider_api_key_id,
      provider_user_id: provider_user_id, provider_team_id: provider_team_id,
      zdr_status: zdr_status, api_key_acls: api_key_acls,
      model_catalog_fingerprint: catalog_fingerprint, verified_at: verified_at, expires_at: expires_at
    )
    ActiveSupport::SecurityUtils.secure_compare(expected, profile_fingerprint)
  rescue KeyError, NoMethodError, TypeError, ArgumentError
    false
  end

  def paid_authorized?
    false
  end

  def send_authorized?
    false
  end

  def tokenization_verified?
    false
  end

  def account_cap_verified?
    false
  end

  def privacy_terms_verified?
    false
  end

  private

  def snapshot_shapes
    {
      api_key_acls: api_key_acls,
      model_aliases: model_aliases,
      model_input_modalities: model_input_modalities,
      model_output_modalities: model_output_modalities
    }.each do |attribute, value|
      errors.add(attribute, :invalid) unless value.is_a?(Array) &&
        value.all? { |item| item.is_a?(String) && item.present? && item.bytesize <= 256 }
    end
    expected_prices = AiWorkspace::XaiAccountProfileVerifier::PRICE_FIELDS.sort + ["unit"]
    errors.add(:api_key_acls, :invalid) unless
      AiWorkspace::XaiAccountProfileVerifier.permitted_acls?(api_key_acls)
    errors.add(:model_pricing, :invalid) unless model_pricing.is_a?(Hash) &&
      model_pricing.keys.sort == expected_prices.sort &&
      model_pricing["unit"] == "usd_cents_per_100m_tokens" &&
      model_pricing.except("unit").values.all? { |value| value.instance_of?(Integer) && value >= 0 }
    errors.add(:model_input_modalities, :invalid) unless model_input_modalities.is_a?(Array) &&
      model_input_modalities.include?("text")
    errors.add(:model_output_modalities, :invalid) unless model_output_modalities.is_a?(Array) &&
      model_output_modalities.include?("text")
  end

  def expiry_follows_verification
    return unless verified_at && expires_at
    errors.add(:expires_at, :invalid) unless expires_at > verified_at
  end
end
