# frozen_string_literal: true

# Server-owned xAI account evidence only. Never persist the API key, billing
# balance, or a spend grant here. Verification is an explicit operator action.
class CreateAiDialogueProviderProfiles < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_dialogue_provider_profiles do |t|
      t.string :provider, null: false
      t.string :model, null: false
      t.string :verification_origin, null: false
      t.string :credential_fingerprint, limit: 64, null: false
      t.string :provider_api_key_id, null: false
      t.string :provider_user_id, null: false
      t.string :provider_team_id, null: false
      t.string :zdr_status, null: false
      t.jsonb :api_key_acls, null: false
      t.string :model_catalog_id, null: false
      t.jsonb :model_aliases, null: false
      t.string :model_fingerprint, null: false
      t.jsonb :model_input_modalities, null: false
      t.jsonb :model_output_modalities, null: false
      t.jsonb :model_pricing, null: false
      t.string :model_catalog_fingerprint, limit: 64, null: false
      t.string :profile_fingerprint, limit: 64, null: false
      t.datetime :verified_at, null: false
      t.datetime :expires_at, null: false
      t.timestamps
      t.index :profile_fingerprint, unique: true, name: "idx_dialogue_provider_profile_fingerprint"
      t.index [:credential_fingerprint, :id], name: "idx_dialogue_provider_profile_credential"
      t.index [:provider_team_id, :provider_api_key_id], name: "idx_dialogue_provider_profile_account"
    end

    add_check_constraint :ai_dialogue_provider_profiles,
      "provider = 'xai' AND model = 'grok-4.3' AND verification_origin IN ('live_api', 'test_fixture')",
      name: "dialogue_provider_profile_identity"
    add_check_constraint :ai_dialogue_provider_profiles,
      "zdr_status IN ('zdr', 'no_zdr')",
      name: "dialogue_provider_profile_zdr"
    add_check_constraint :ai_dialogue_provider_profiles,
      "credential_fingerprint ~ '^[0-9a-f]{64}$' AND model_catalog_fingerprint ~ '^[0-9a-f]{64}$' AND profile_fingerprint ~ '^[0-9a-f]{64}$'",
      name: "dialogue_provider_profile_fingerprints"
    add_check_constraint :ai_dialogue_provider_profiles,
      "length(provider_api_key_id) BETWEEN 1 AND 128 AND length(provider_user_id) BETWEEN 1 AND 128 AND length(provider_team_id) BETWEEN 1 AND 128 AND length(model_catalog_id) BETWEEN 1 AND 128 AND length(model_fingerprint) BETWEEN 1 AND 128",
      name: "dialogue_provider_profile_identifiers"
    add_check_constraint :ai_dialogue_provider_profiles,
      "jsonb_typeof(api_key_acls) = 'array' AND jsonb_typeof(model_aliases) = 'array' AND jsonb_typeof(model_input_modalities) = 'array' AND jsonb_typeof(model_output_modalities) = 'array' AND jsonb_typeof(model_pricing) = 'object'",
      name: "dialogue_provider_profile_snapshot_shape"
    add_check_constraint :ai_dialogue_provider_profiles,
      "verified_at < expires_at",
      name: "dialogue_provider_profile_expiry"
  end
end
