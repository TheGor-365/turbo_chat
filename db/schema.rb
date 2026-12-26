# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_26_190000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "active_storage_attachments", force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "ai_account_writing_preferences", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "profile_id", limit: 24
    t.string "writing_style", limit: 48, default: "polish_clarity", null: false
    t.string "language", limit: 8, default: "auto", null: false
    t.string "tone", limit: 24, default: "neutral", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_ai_account_writing_preferences_on_user_id", unique: true
  end

  create_table "ai_conversation_goals", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.string "purpose", limit: 500, null: false
    t.text "constraints"
    t.string "desired_outcome", limit: 500
    t.integer "revision", default: 1, null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id", "user_id"], name: "index_ai_conversation_goals_personal_room_scope", unique: true
    t.index ["room_id"], name: "index_ai_conversation_goals_on_room_id"
    t.index ["user_id"], name: "index_ai_conversation_goals_on_user_id"
  end

  create_table "ai_deliverable_revisions", force: :cascade do |t|
    t.bigint "ai_deliverable_id", null: false
    t.bigint "author_id", null: false
    t.integer "version", null: false
    t.text "body_markdown", null: false
    t.jsonb "source_message_ids", default: [], null: false
    t.string "body_sha256", limit: 64, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_deliverable_id", "version"], name: "index_ai_deliverable_revisions_unique_version", unique: true
    t.index ["author_id"], name: "index_ai_deliverable_revisions_on_author_id"
  end

  create_table "ai_deliverables", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "owner_id", null: false
    t.string "kind", limit: 40, null: false
    t.string "state", limit: 24, default: "draft", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["owner_id"], name: "index_ai_deliverables_on_owner_id"
    t.index ["room_id", "owner_id", "created_at"], name: "index_ai_deliverables_room_owner_created"
    t.index ["room_id"], name: "index_ai_deliverables_on_room_id"
  end

  create_table "ai_dialogue_consent_events", force: :cascade do |t|
    t.bigint "ai_dialogue_policy_revision_id", null: false
    t.bigint "user_id", null: false
    t.bigint "membership_id", null: false
    t.boolean "granted", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_policy_revision_id", "id"], name: "idx_dialogue_consent_history"
    t.index ["user_id"], name: "index_ai_dialogue_consent_events_on_user_id"
  end

  create_table "ai_dialogue_intake_activation_events", force: :cascade do |t|
    t.bigint "ai_dialogue_policy_revision_id", null: false
    t.bigint "consent_event_id", null: false
    t.boolean "enabled", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_policy_revision_id", "id"], name: "idx_dialogue_intake_activation_history"
    t.check_constraint "consent_event_id > 0", name: "dialogue_intake_activation_consent"
  end

  create_table "ai_dialogue_live_owner_proposals", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "owner_id", null: false
    t.bigint "ai_dialogue_simulation_id", null: false
    t.bigint "ai_usage_reservation_id", null: false
    t.bigint "ai_knowledge_asset_id", null: false
    t.bigint "source_message_id", null: false
    t.bigint "ai_dialogue_policy_revision_id", null: false
    t.integer "policy_revision", null: false
    t.integer "knowledge_asset_revision", null: false
    t.string "request_hmac", limit: 64, null: false
    t.string "response_hmac", limit: 64, null: false
    t.string "faq_hmac", limit: 64, null: false
    t.text "candidate_body", null: false
    t.string "status", default: "pending", limit: 16, null: false
    t.datetime "reviewed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_simulation_id"], name: "idx_live_owner_proposal_run", unique: true
    t.index ["ai_usage_reservation_id"], name: "idx_live_owner_proposal_reservation", unique: true
    t.index ["ai_knowledge_asset_id"], name: "idx_live_owner_proposal_asset"
    t.index ["source_message_id"], name: "idx_live_owner_proposal_source"
    t.index ["owner_id"], name: "index_ai_dialogue_live_owner_proposals_on_owner_id"
    t.index ["owner_id", "status", "created_at"], name: "idx_live_owner_proposal_inbox"
    t.index ["room_id"], name: "index_ai_dialogue_live_owner_proposals_on_room_id"
    t.check_constraint "char_length(candidate_body) BETWEEN 1 AND 2400", name: "live_owner_proposal_candidate_size"
    t.check_constraint "faq_hmac::text ~ '^[0-9a-f]{64}$'::text AND response_hmac::text ~ '^[0-9a-f]{64}$'::text AND request_hmac::text ~ '^[0-9a-f]{64}$'::text", name: "live_owner_proposal_hmacs"
    t.check_constraint "(status::text = 'pending'::text AND reviewed_at IS NULL) OR (status::text <> 'pending'::text AND reviewed_at IS NOT NULL)", name: "live_owner_proposal_review_time"
    t.check_constraint "knowledge_asset_revision >= 0 AND policy_revision > 0", name: "live_owner_proposal_revisions"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'accepted'::character varying::text, 'rejected'::character varying::text, 'stale'::character varying::text])", name: "live_owner_proposal_status"
    t.foreign_key "ai_dialogue_policy_revisions", on_delete: :cascade
    t.foreign_key "ai_dialogue_simulations", on_delete: :cascade
    t.foreign_key "ai_usage_reservations", on_delete: :restrict
    t.foreign_key "rooms", on_delete: :cascade
    t.foreign_key "users", column: "owner_id", on_delete: :cascade
  end

  create_table "ai_dialogue_owner_receipts", force: :cascade do |t|
    t.bigint "ai_dialogue_policy_revision_id"
    t.bigint "ai_dialogue_simulation_event_id"
    t.datetime "acknowledged_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_policy_revision_id"], name: "idx_dialogue_receipt_policy", unique: true
    t.index ["ai_dialogue_simulation_event_id"], name: "idx_dialogue_receipt_event", unique: true
    t.check_constraint "(ai_dialogue_policy_revision_id IS NULL) <> (ai_dialogue_simulation_event_id IS NULL)", name: "dialogue_receipt_exact_source"
  end

  create_table "ai_dialogue_owner_transport_events", force: :cascade do |t|
    t.bigint "ai_dialogue_owner_receipt_id", null: false
    t.integer "sequence", null: false
    t.string "event", limit: 40, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_owner_receipt_id", "sequence"], name: "idx_owner_transport_sequence", unique: true
    t.check_constraint "event::text = ANY (ARRAY['simulate_dispatch'::character varying::text, 'simulate_pre_dispatch_failure'::character varying::text, 'explicit_retry'::character varying::text, 'simulate_transport_acceptance'::character varying::text, 'simulate_definitive_rejection'::character varying::text, 'simulate_timeout'::character varying::text, 'simulate_disconnect'::character varying::text])", name: "owner_transport_event_allowed"
    t.check_constraint "sequence >= 1 AND sequence <= 5", name: "owner_transport_sequence_bound"
  end

  create_table "ai_dialogue_paid_grant_events", force: :cascade do |t|
    t.bigint "ai_dialogue_policy_revision_id", null: false
    t.bigint "activation_event_id", null: false
    t.bigint "previous_event_id"
    t.string "origin", null: false
    t.boolean "granted", null: false
    t.string "provider_model", null: false
    t.string "purpose", null: false
    t.string "profile_fingerprint", limit: 64, null: false
    t.bigint "max_total_ticks", null: false
    t.bigint "max_request_ticks", null: false
    t.integer "max_turns", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_policy_revision_id", "id"], name: "idx_dialogue_paid_grant_history"
    t.index ["ai_dialogue_policy_revision_id"], name: "idx_dialogue_paid_grant_root", unique: true, where: "(previous_event_id IS NULL)"
    t.index ["previous_event_id"], name: "idx_dialogue_paid_grant_successor", unique: true, where: "(previous_event_id IS NOT NULL)"
    t.check_constraint "activation_event_id > 0 AND (previous_event_id IS NULL OR previous_event_id > 0) AND (granted OR previous_event_id IS NOT NULL)", name: "dialogue_paid_grant_identity"
    t.check_constraint "max_request_ticks > 0 AND max_total_ticks >= max_request_ticks AND max_turns > 0 AND profile_fingerprint::text ~ '^[0-9a-f]{64}$'::text", name: "dialogue_paid_grant_bounds"
    t.check_constraint "purpose::text = 'reply_unattended'::text AND provider_model::text = 'grok-4.3'::text AND (origin::text = ANY (ARRAY['test_rehearsal'::character varying::text, 'live_pilot'::character varying::text]))", name: "dialogue_paid_grant_origin"
  end

  create_table "ai_dialogue_policy_revisions", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.integer "revision", null: false
    t.string "mode", limit: 16, null: false
    t.bigint "actor_membership_id"
    t.bigint "peer_membership_id"
    t.bigint "peer_id"
    t.datetime "enabled_at"
    t.bigint "max_spend_ticks"
    t.integer "max_turns"
    t.integer "max_duration_seconds"
    t.integer "goal_revision"
    t.integer "personal_revision"
    t.string "context_fingerprint", limit: 64
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "configuration"
    t.string "publication_origin", limit: 16, default: "unclassified", null: false
    t.index ["room_id", "user_id", "revision"], name: "idx_dialogue_policy_revision", unique: true
    t.index ["room_id"], name: "index_ai_dialogue_policy_revisions_on_room_id"
    t.index ["user_id"], name: "index_ai_dialogue_policy_revisions_on_user_id"
    t.check_constraint "configuration IS NULL OR mode::text <> 'off'::text AND jsonb_typeof(configuration) = 'object'::text", name: "dialogue_policy_configuration_shape"
    t.check_constraint "mode::text = 'off'::text OR actor_membership_id IS NOT NULL AND peer_membership_id IS NOT NULL AND peer_id IS NOT NULL AND peer_id <> user_id AND enabled_at IS NOT NULL AND max_spend_ticks IS NOT NULL AND max_spend_ticks > 0 AND max_turns IS NOT NULL AND max_turns > 0 AND max_duration_seconds IS NOT NULL AND max_duration_seconds > 0 AND goal_revision IS NOT NULL AND goal_revision > 0 AND personal_revision IS NOT NULL AND personal_revision >= 0 AND context_fingerprint IS NOT NULL", name: "dialogue_policy_active_bounds"
    t.check_constraint "publication_origin::text = ANY (ARRAY['unclassified'::character varying::text, 'offline'::character varying::text, 'product_setup'::character varying::text])", name: "dialogue_policy_publication_origin"
    t.check_constraint "revision > 0 AND (mode::text = ANY (ARRAY['off'::character varying::text, 'suggest'::character varying::text, 'auto_limited'::character varying::text, 'autonomous'::character varying::text]))", name: "dialogue_policy_mode_revision"
  end

  create_table "ai_dialogue_provider_profiles", force: :cascade do |t|
    t.string "provider", null: false
    t.string "model", null: false
    t.string "verification_origin", null: false
    t.string "credential_fingerprint", limit: 64, null: false
    t.string "provider_api_key_id", null: false
    t.string "provider_user_id", null: false
    t.string "provider_team_id", null: false
    t.string "zdr_status", null: false
    t.jsonb "api_key_acls", null: false
    t.string "model_catalog_id", null: false
    t.jsonb "model_aliases", null: false
    t.string "model_fingerprint", null: false
    t.jsonb "model_input_modalities", null: false
    t.jsonb "model_output_modalities", null: false
    t.jsonb "model_pricing", null: false
    t.string "model_catalog_fingerprint", limit: 64, null: false
    t.string "profile_fingerprint", limit: 64, null: false
    t.datetime "verified_at", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["credential_fingerprint", "id"], name: "idx_dialogue_provider_profile_credential"
    t.index ["profile_fingerprint"], name: "idx_dialogue_provider_profile_fingerprint", unique: true
    t.index ["provider_team_id", "provider_api_key_id"], name: "idx_dialogue_provider_profile_account"
    t.check_constraint "credential_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND model_catalog_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND profile_fingerprint::text ~ '^[0-9a-f]{64}$'::text", name: "dialogue_provider_profile_fingerprints"
    t.check_constraint "jsonb_typeof(api_key_acls) = 'array'::text AND jsonb_typeof(model_aliases) = 'array'::text AND jsonb_typeof(model_input_modalities) = 'array'::text AND jsonb_typeof(model_output_modalities) = 'array'::text AND jsonb_typeof(model_pricing) = 'object'::text", name: "dialogue_provider_profile_snapshot_shape"
    t.check_constraint "length(provider_api_key_id::text) >= 1 AND length(provider_api_key_id::text) <= 128 AND length(provider_user_id::text) >= 1 AND length(provider_user_id::text) <= 128 AND length(provider_team_id::text) >= 1 AND length(provider_team_id::text) <= 128 AND length(model_catalog_id::text) >= 1 AND length(model_catalog_id::text) <= 128 AND length(model_fingerprint::text) >= 1 AND length(model_fingerprint::text) <= 128", name: "dialogue_provider_profile_identifiers"
    t.check_constraint "provider::text = 'xai'::text AND model::text = 'grok-4.3'::text AND (verification_origin::text = ANY (ARRAY['live_api'::character varying::text, 'test_fixture'::character varying::text]))", name: "dialogue_provider_profile_identity"
    t.check_constraint "verified_at < expires_at", name: "dialogue_provider_profile_expiry"
    t.check_constraint "zdr_status::text = ANY (ARRAY['zdr'::character varying::text, 'no_zdr'::character varying::text])", name: "dialogue_provider_profile_zdr"
  end

  create_table "ai_dialogue_simulation_events", force: :cascade do |t|
    t.bigint "ai_dialogue_simulation_id", null: false
    t.integer "sequence", null: false
    t.string "event", limit: 32, null: false
    t.string "state", limit: 32, null: false
    t.string "reason", limit: 32
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "product_evidence_fingerprint", limit: 64
    t.index ["ai_dialogue_simulation_id", "sequence"], name: "idx_dialogue_simulation_sequence", unique: true
    t.check_constraint "(state::text = ANY (ARRAY['paused'::character varying::text, 'escalated'::character varying::text, 'failed'::character varying::text])) AND reason IS NOT NULL OR (state::text <> ALL (ARRAY['paused'::character varying::text, 'escalated'::character varying::text, 'failed'::character varying::text])) AND reason IS NULL", name: "dialogue_simulation_stop_reason"
    t.check_constraint "product_evidence_fingerprint IS NULL OR product_evidence_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND sequence = 5 AND (event::text = 'plan_suggestion'::text AND state::text = 'awaiting_approval'::text OR event::text = 'escalate'::text AND state::text = 'escalated'::text)", name: "dialogue_product_result_evidence"
    t.check_constraint "sequence >= 1 AND sequence <= 8", name: "dialogue_simulation_sequence"
    t.check_constraint "state::text = ANY (ARRAY['eligible'::character varying::text, 'queue_planned'::character varying::text, 'context_planned'::character varying::text, 'policy_checked'::character varying::text, 'awaiting_approval'::character varying::text, 'generation_planned'::character varying::text, 'validation_pending'::character varying::text, 'validated'::character varying::text, 'simulation_completed'::character varying::text, 'paused'::character varying::text, 'escalated'::character varying::text, 'failed'::character varying::text])", name: "dialogue_simulation_state"
  end

  create_table "ai_dialogue_simulations", force: :cascade do |t|
    t.bigint "ai_dialogue_policy_revision_id", null: false
    t.bigint "source_message_id", null: false
    t.bigint "consent_event_id", null: false
    t.integer "machine_version", null: false
    t.string "script_sha256", limit: 64, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source_version", limit: 27
    t.bigint "activation_event_id"
    t.index ["ai_dialogue_policy_revision_id", "source_message_id"], name: "idx_dialogue_simulation_source", unique: true
    t.check_constraint "activation_event_id IS NULL OR activation_event_id > 0 AND source_version IS NOT NULL", name: "dialogue_simulation_activation_identity"
    t.check_constraint "source_message_id > 0 AND consent_event_id > 0 AND machine_version > 0 AND script_sha256::text ~ '^[0-9a-f]{64}$'::text", name: "dialogue_simulation_identity"
    t.check_constraint "source_version IS NULL OR char_length(source_version::text) = 27", name: "dialogue_simulation_source_version"
  end

  create_table "ai_evidence_review_events", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "message_id", null: false
    t.bigint "reviewer_id", null: false
    t.string "source_version_sha256", limit: 64, null: false
    t.string "stance", limit: 20, null: false
    t.string "request_key", limit: 36, null: false
    t.datetime "created_at", null: false
    t.index ["message_id"], name: "index_ai_evidence_review_events_on_message_id"
    t.index ["reviewer_id", "request_key"], name: "index_ai_evidence_reviews_idempotency", unique: true
    t.index ["reviewer_id"], name: "index_ai_evidence_review_events_on_reviewer_id"
    t.index ["room_id", "message_id", "reviewer_id", "id"], name: "index_ai_evidence_reviews_latest"
    t.index ["room_id"], name: "index_ai_evidence_review_events_on_room_id"
    t.check_constraint "length(source_version_sha256::text) = 64", name: "ai_evidence_reviews_version_length"
    t.check_constraint "stance::text = ANY (ARRAY['acknowledged'::character varying::text, 'disputed'::character varying::text, 'withdrawn'::character varying::text])", name: "ai_evidence_reviews_allowed_stance"
  end

  create_table "ai_knowledge_assets", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "owner_id", null: false
    t.bigint "shared_membership_id"
    t.text "body", null: false
    t.string "body_sha256", limit: 64, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["owner_id"], name: "index_ai_knowledge_assets_on_owner_id"
    t.index ["room_id"], name: "index_ai_knowledge_assets_on_room_id"
    t.index ["shared_membership_id"], name: "index_ai_knowledge_assets_on_shared_membership_id"
    t.check_constraint "char_length(body) >= 1 AND char_length(body) <= 2400 AND octet_length(body) <= 9600", name: "knowledge_assets_body_bounds"
    t.check_constraint "lock_version >= 0", name: "knowledge_assets_nonnegative_lock"
  end

  create_table "ai_personal_enablements", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.boolean "enabled", null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_ai_personal_enablements_on_user_id", unique: true
    t.check_constraint "lock_version >= 0", name: "ai_personal_enablements_nonnegative_lock"
  end

  create_table "ai_room_context_consents", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.datetime "granted_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id", "user_id"], name: "index_ai_room_context_consents_unique_member", unique: true
    t.index ["room_id"], name: "index_ai_room_context_consents_on_room_id"
    t.index ["user_id"], name: "index_ai_room_context_consents_on_user_id"
  end

  create_table "ai_room_custom_writing_preferences", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.string "writing_style", limit: 48, null: false
    t.string "language", limit: 8, null: false
    t.string "tone", limit: 24, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_ai_room_custom_writing_preferences_on_room_id"
    t.index ["user_id", "room_id"], name: "index_ai_room_custom_writing_preferences_member_scope", unique: true
    t.index ["user_id"], name: "index_ai_room_custom_writing_preferences_on_user_id"
    t.check_constraint "lock_version >= 0", name: "custom_writing_preferences_nonnegative_lock"
  end

  create_table "ai_room_shared_writing_preferences", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "editor_id"
    t.string "profile_id", limit: 24
    t.string "writing_style", limit: 48, null: false
    t.string "language", limit: 8, null: false
    t.string "tone", limit: 24, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["editor_id"], name: "index_ai_room_shared_writing_preferences_on_editor_id"
    t.index ["room_id"], name: "index_ai_room_shared_writing_preferences_on_room_id", unique: true
    t.check_constraint "lock_version >= 0", name: "shared_writing_preferences_nonnegative_lock"
  end

  create_table "ai_room_writing_preferences", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.string "profile_id", limit: 24
    t.string "writing_style", limit: 48, default: "polish_clarity", null: false
    t.string "language", limit: 8, default: "auto", null: false
    t.string "tone", limit: 24, default: "neutral", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_ai_room_writing_preferences_on_room_id"
    t.index ["user_id", "room_id"], name: "index_ai_room_writing_preferences_member_scope", unique: true
    t.index ["user_id"], name: "index_ai_room_writing_preferences_on_user_id"
  end

  create_table "ai_usage_reservations", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.string "request_key_hash", limit: 64, null: false
    t.string "purpose", limit: 36, null: false
    t.string "state", limit: 16, default: "reserved", null: false
    t.bigint "reserved_ticks", null: false
    t.bigint "allocated_ticks", null: false
    t.bigint "actual_ticks"
    t.date "day_utc", null: false
    t.date "month_utc", null: false
    t.datetime "uncertain_at"
    t.datetime "settled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "operation_fingerprint", limit: 64
    t.bigint "dialogue_simulation_id"
    t.string "product_evidence_fingerprint", limit: 64
    t.datetime "product_test_dispatch_intent_at"
    t.bigint "live_paid_grant_event_id"
    t.datetime "live_dispatch_intent_at"
    t.string "live_dispatch_request_hmac", limit: 64
    t.string "live_dispatch_evidence_fingerprint", limit: 64
    t.datetime "live_response_observed_at"
    t.string "live_response_origin", limit: 20
    t.string "live_response_status", limit: 48
    t.string "live_response_receipt_hmac", limit: 64
    t.string "live_provider_response_id_hmac", limit: 64
    t.string "live_structured_response_hmac", limit: 64
    t.bigint "live_response_input_tokens"
    t.bigint "live_response_output_tokens"
    t.bigint "live_response_cost_ticks"
    t.string "live_tls_peer_sha256", limit: 64
    t.string "live_tls_body_hmac", limit: 64
    t.string "live_tls_exchange_hmac", limit: 64
    t.string "live_response_retention", limit: 8
    t.index ["dialogue_simulation_id"], name: "idx_usage_dialogue_simulation", unique: true, where: "(dialogue_simulation_id IS NOT NULL)"
    t.index ["live_paid_grant_event_id"], name: "idx_usage_live_paid_grant", where: "(live_paid_grant_event_id IS NOT NULL)"
    t.index ["live_provider_response_id_hmac"], name: "idx_usage_unique_native_response", unique: true, where: "(((live_response_origin)::text = 'http_observed'::text) AND (live_provider_response_id_hmac IS NOT NULL))"
    t.index ["month_utc"], name: "index_ai_usage_reservations_global_month"
    t.index ["request_key_hash"], name: "index_ai_usage_reservations_unique_request", unique: true
    t.index ["room_id", "month_utc"], name: "index_ai_usage_reservations_room_month"
    t.index ["room_id"], name: "index_ai_usage_reservations_on_room_id"
    t.index ["user_id", "day_utc"], name: "index_ai_usage_reservations_user_day"
    t.index ["user_id", "month_utc"], name: "index_ai_usage_reservations_user_month"
    t.index ["user_id", "operation_fingerprint", "created_at"], name: "index_ai_usage_reservations_operation_cooldown"
    t.index ["user_id"], name: "index_ai_usage_reservations_on_user_id"
    t.check_constraint "dialogue_simulation_id IS NULL OR dialogue_simulation_id > 0 AND purpose::text = 'reply_unattended'::text AND operation_fingerprint IS NOT NULL", name: "usage_dialogue_attribution"
    t.check_constraint "live_dispatch_intent_at IS NULL AND live_dispatch_request_hmac IS NULL AND live_dispatch_evidence_fingerprint IS NULL OR live_dispatch_intent_at IS NOT NULL AND live_dispatch_request_hmac IS NOT NULL AND live_dispatch_evidence_fingerprint IS NOT NULL AND live_paid_grant_event_id IS NOT NULL AND live_dispatch_request_hmac::text ~ '^[0-9a-f]{64}$'::text AND live_dispatch_evidence_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND uncertain_at IS NOT NULL AND live_dispatch_intent_at = uncertain_at AND live_dispatch_intent_at >= created_at AND (state::text = 'uncertain'::text AND actual_ticks IS NULL AND settled_at IS NULL AND allocated_ticks = reserved_ticks OR state::text = 'settled'::text AND live_response_observed_at IS NOT NULL AND live_response_origin::text = 'http_observed'::text AND live_tls_exchange_hmac IS NOT NULL AND live_response_cost_ticks IS NOT NULL AND live_response_cost_ticks > 0 AND actual_ticks IS NOT NULL AND actual_ticks = live_response_cost_ticks AND allocated_ticks = actual_ticks AND settled_at IS NOT NULL AND settled_at >= live_response_observed_at)", name: "usage_live_dispatch_intent"
    t.check_constraint "live_paid_grant_event_id IS NULL OR live_paid_grant_event_id > 0 AND dialogue_simulation_id IS NOT NULL AND product_evidence_fingerprint IS NULL AND product_test_dispatch_intent_at IS NULL", name: "usage_live_paid_grant_binding"
    t.check_constraint "live_response_observed_at IS NULL AND live_response_origin IS NULL AND live_response_status IS NULL AND live_response_receipt_hmac IS NULL AND live_provider_response_id_hmac IS NULL AND live_structured_response_hmac IS NULL AND live_response_input_tokens IS NULL AND live_response_output_tokens IS NULL AND live_response_cost_ticks IS NULL OR live_response_observed_at IS NOT NULL AND live_response_origin IS NOT NULL AND live_response_status IS NOT NULL AND live_response_receipt_hmac IS NOT NULL AND live_response_input_tokens IS NOT NULL AND live_response_output_tokens IS NOT NULL AND live_response_cost_ticks IS NOT NULL AND live_dispatch_intent_at IS NOT NULL AND live_response_observed_at >= live_dispatch_intent_at AND live_response_origin::text ~ '^(fixture_transport|http_observed)$'::text AND live_response_status::text ~ '^(structure_observed|reported_output_exceeds_request|reported_cost_exceeds_reservation|invalid_structured_output)$'::text AND live_response_receipt_hmac::text ~ '^[0-9a-f]{64}$'::text AND (live_provider_response_id_hmac IS NULL OR live_provider_response_id_hmac::text ~ '^[0-9a-f]{64}$'::text) AND (live_structured_response_hmac IS NULL OR live_structured_response_hmac::text ~ '^[0-9a-f]{64}$'::text) AND (live_response_status::text = 'structure_observed'::text AND live_structured_response_hmac IS NOT NULL OR live_response_status::text <> 'structure_observed'::text AND live_structured_response_hmac IS NULL) AND live_response_input_tokens > 0 AND live_response_output_tokens > 0 AND live_response_cost_ticks >= 0", name: "usage_live_response_observation"
    t.check_constraint "live_response_retention IS NULL OR live_tls_exchange_hmac IS NOT NULL AND live_response_origin IS NOT NULL AND live_response_origin::text = 'http_observed'::text AND (live_response_retention::text = ANY (ARRAY['enabled'::character varying, 'disabled'::character varying, 'missing'::character varying, 'invalid'::character varying]::text[]))", name: "usage_live_response_retention"
    t.check_constraint "live_tls_peer_sha256 IS NULL AND live_tls_body_hmac IS NULL AND live_tls_exchange_hmac IS NULL OR live_response_origin IS NOT NULL AND live_response_origin::text = 'http_observed'::text AND live_provider_response_id_hmac IS NOT NULL AND live_tls_peer_sha256 IS NOT NULL AND live_tls_peer_sha256::text ~ '^[0-9a-f]{64}$'::text AND live_tls_body_hmac IS NOT NULL AND live_tls_body_hmac::text ~ '^[0-9a-f]{64}$'::text AND live_tls_exchange_hmac IS NOT NULL AND live_tls_exchange_hmac::text ~ '^[0-9a-f]{64}$'::text", name: "usage_live_tls_evidence"
    t.check_constraint "product_evidence_fingerprint IS NULL OR product_evidence_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND dialogue_simulation_id IS NOT NULL AND dialogue_simulation_id > 0 AND purpose::text = 'reply_unattended'::text AND operation_fingerprint IS NOT NULL", name: "usage_product_evidence_binding"
    t.check_constraint "product_test_dispatch_intent_at IS NULL OR product_evidence_fingerprint IS NOT NULL AND state::text = 'uncertain'::text AND uncertain_at IS NOT NULL AND product_test_dispatch_intent_at = uncertain_at AND actual_ticks IS NULL AND settled_at IS NULL AND allocated_ticks = reserved_ticks AND product_test_dispatch_intent_at >= created_at", name: "usage_product_test_dispatch_intent"
    t.check_constraint "reserved_ticks > 0 AND allocated_ticks >= 0 AND (actual_ticks IS NULL OR actual_ticks >= 0)", name: "ai_usage_reservations_nonnegative_ticks"
  end

  create_table "conversation_notification_preferences", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.boolean "muted", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_conversation_notification_preferences_on_room_id"
    t.index ["user_id", "room_id"], name: "index_conversation_notification_preferences_unique", unique: true
    t.index ["user_id"], name: "index_conversation_notification_preferences_on_user_id"
  end

  create_table "conversation_read_states", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.bigint "last_read_message_id", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_conversation_read_states_on_room_id"
    t.index ["user_id", "room_id"], name: "index_conversation_read_states_on_user_and_room", unique: true
    t.index ["user_id"], name: "index_conversation_read_states_on_user_id"
    t.check_constraint "last_read_message_id >= 0", name: "conversation_read_states_nonnegative_cursor"
  end

  create_table "joinables", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_joinables_on_room_id"
    t.index ["user_id", "room_id"], name: "index_joinables_on_user_and_room_unique", unique: true
    t.index ["user_id"], name: "index_joinables_on_user_id"
  end

  create_table "message_reactions", force: :cascade do |t|
    t.bigint "message_id", null: false
    t.bigint "user_id", null: false
    t.string "emoji", limit: 16, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id", "user_id", "emoji"], name: "index_message_reactions_on_message_user_emoji", unique: true
    t.index ["message_id"], name: "index_message_reactions_on_message_id"
    t.index ["user_id"], name: "index_message_reactions_on_user_id"
  end

  create_table "messages", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.text "body"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "reply_to_id"
    t.boolean "ai_assisted", default: false, null: false
    t.string "origin", limit: 32
    t.index ["reply_to_id"], name: "index_messages_on_reply_to_id"
    t.index ["room_id", "created_at"], name: "index_messages_on_room_id_and_created_at"
    t.index ["room_id"], name: "index_messages_on_room_id"
    t.index ["user_id"], name: "index_messages_on_user_id"
    t.check_constraint "origin IS NULL OR origin::text = 'manual'::text AND ai_assisted = false OR (origin::text = ANY (ARRAY['ai_edited'::character varying::text, 'ai_generated'::character varying::text, 'ai_assisted_legacy'::character varying::text, 'synthetic'::character varying::text])) AND ai_assisted = true", name: "messages_origin_consistent"
  end

  create_table "notifications", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.bigint "message_id", null: false
    t.string "event_key", limit: 96, null: false
    t.string "kind", limit: 32, default: "new_message", null: false
    t.datetime "read_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id"], name: "index_notifications_on_message_id"
    t.index ["room_id"], name: "index_notifications_on_room_id"
    t.index ["user_id", "event_key"], name: "index_notifications_user_event_key", unique: true
    t.index ["user_id", "read_at", "created_at"], name: "index_notifications_user_unread_recent"
    t.index ["user_id", "room_id", "message_id"], name: "index_notifications_user_room_message"
    t.index ["user_id"], name: "index_notifications_on_user_id"
    t.check_constraint "kind::text = 'new_message'::text", name: "notifications_supported_kind"
  end

  create_table "participants", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "group_role", limit: 16
    t.index ["room_id"], name: "index_participants_on_room_id"
    t.index ["user_id", "room_id"], name: "index_participants_on_user_and_room_unique", unique: true
    t.index ["user_id"], name: "index_participants_on_user_id"
    t.check_constraint "group_role IS NULL OR (group_role::text = ANY (ARRAY['owner'::character varying::text, 'member'::character varying::text]))", name: "participants_supported_group_role"
  end

  create_table "private_group_invitations", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.bigint "invited_by_id", null: false
    t.string "status", limit: 16, default: "pending", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["invited_by_id"], name: "index_private_group_invitations_on_invited_by_id"
    t.index ["room_id", "user_id"], name: "index_group_invitations_room_user", unique: true
    t.index ["room_id"], name: "index_private_group_invitations_on_room_id"
    t.index ["user_id", "status", "created_at"], name: "index_group_invitations_inbox"
    t.index ["user_id"], name: "index_private_group_invitations_on_user_id"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'accepted'::character varying::text, 'declined'::character varying::text, 'revoked'::character varying::text])", name: "group_invitations_supported_status"
  end

  create_table "revoked_login_sessions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "session_digest", limit: 64, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["session_digest"], name: "index_revoked_login_sessions_on_session_digest", unique: true
    t.index ["user_id"], name: "index_revoked_login_sessions_on_user_id"
  end

  create_table "room_ai_instruction_revisions", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "editor_id"
    t.integer "revision_number", null: false
    t.text "content", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["editor_id"], name: "index_room_ai_instruction_revisions_on_editor_id"
    t.index ["room_id", "revision_number"], name: "index_room_ai_instructions_unique_revision", unique: true
    t.index ["room_id"], name: "index_room_ai_instruction_revisions_on_room_id"
  end

  create_table "rooms", force: :cascade do |t|
    t.string "name"
    t.boolean "is_private", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "last_message_at"
    t.string "kind", limit: 32
    t.bigint "owner_id"
    t.index ["kind"], name: "index_rooms_on_kind"
    t.index ["name"], name: "index_rooms_on_name", unique: true
    t.check_constraint "kind IS NULL OR (kind::text = ANY (ARRAY['public_room'::character varying::text, 'direct_message'::character varying::text, 'private_group'::character varying::text]))", name: "rooms_supported_kind"
    t.check_constraint "kind::text IS DISTINCT FROM 'private_group'::text OR is_private = true AND owner_id IS NOT NULL", name: "private_group_requires_owner"
  end

  create_table "users", force: :cascade do |t|
    t.string "email", default: "", null: false
    t.string "avatar"
    t.string "encrypted_password", default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at"
    t.datetime "remember_created_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "status", default: 0
    t.integer "role"
    t.integer "current_room"
    t.boolean "share_presence", default: true, null: false
    t.string "display_name", limit: 48
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "ai_account_writing_preferences", "users"
  add_foreign_key "ai_conversation_goals", "rooms"
  add_foreign_key "ai_conversation_goals", "users"
  add_foreign_key "ai_deliverable_revisions", "ai_deliverables"
  add_foreign_key "ai_deliverable_revisions", "users", column: "author_id"
  add_foreign_key "ai_deliverables", "rooms"
  add_foreign_key "ai_deliverables", "users", column: "owner_id"
  add_foreign_key "ai_dialogue_consent_events", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_consent_events", "users", on_delete: :cascade
  add_foreign_key "ai_dialogue_intake_activation_events", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_owner_receipts", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_owner_receipts", "ai_dialogue_simulation_events", on_delete: :cascade
  add_foreign_key "ai_dialogue_owner_transport_events", "ai_dialogue_owner_receipts", on_delete: :cascade
  add_foreign_key "ai_dialogue_paid_grant_events", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_policy_revisions", "rooms", on_delete: :cascade
  add_foreign_key "ai_dialogue_policy_revisions", "users", on_delete: :cascade
  add_foreign_key "ai_dialogue_simulation_events", "ai_dialogue_simulations", on_delete: :cascade
  add_foreign_key "ai_dialogue_simulations", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_evidence_review_events", "messages"
  add_foreign_key "ai_evidence_review_events", "rooms"
  add_foreign_key "ai_evidence_review_events", "users", column: "reviewer_id"
  add_foreign_key "ai_knowledge_assets", "participants", column: "shared_membership_id", on_delete: :nullify
  add_foreign_key "ai_knowledge_assets", "rooms", on_delete: :cascade
  add_foreign_key "ai_knowledge_assets", "users", column: "owner_id", on_delete: :cascade
  add_foreign_key "ai_personal_enablements", "users", on_delete: :cascade
  add_foreign_key "ai_room_context_consents", "rooms"
  add_foreign_key "ai_room_context_consents", "users"
  add_foreign_key "ai_room_custom_writing_preferences", "rooms", on_delete: :cascade
  add_foreign_key "ai_room_custom_writing_preferences", "users", on_delete: :cascade
  add_foreign_key "ai_room_shared_writing_preferences", "rooms", on_delete: :cascade
  add_foreign_key "ai_room_shared_writing_preferences", "users", column: "editor_id", on_delete: :nullify
  add_foreign_key "ai_room_writing_preferences", "rooms"
  add_foreign_key "ai_room_writing_preferences", "users"
  add_foreign_key "ai_usage_reservations", "rooms"
  add_foreign_key "ai_usage_reservations", "users"
  add_foreign_key "conversation_notification_preferences", "rooms", on_delete: :cascade
  add_foreign_key "conversation_notification_preferences", "users", on_delete: :cascade
  add_foreign_key "conversation_read_states", "rooms", on_delete: :cascade
  add_foreign_key "conversation_read_states", "users", on_delete: :cascade
  add_foreign_key "joinables", "rooms"
  add_foreign_key "joinables", "users"
  add_foreign_key "message_reactions", "messages", on_delete: :cascade
  add_foreign_key "message_reactions", "users", on_delete: :cascade
  add_foreign_key "messages", "messages", column: "reply_to_id", on_delete: :nullify
  add_foreign_key "messages", "rooms"
  add_foreign_key "messages", "users"
  add_foreign_key "notifications", "messages", on_delete: :cascade
  add_foreign_key "notifications", "rooms", on_delete: :cascade
  add_foreign_key "notifications", "users", on_delete: :cascade
  add_foreign_key "participants", "rooms"
  add_foreign_key "participants", "users"
  add_foreign_key "private_group_invitations", "rooms", on_delete: :cascade
  add_foreign_key "private_group_invitations", "users", column: "invited_by_id", on_delete: :cascade
  add_foreign_key "private_group_invitations", "users", on_delete: :cascade
  add_foreign_key "revoked_login_sessions", "users", on_delete: :cascade
  add_foreign_key "room_ai_instruction_revisions", "rooms"
  add_foreign_key "room_ai_instruction_revisions", "users", column: "editor_id"
  add_foreign_key "rooms", "users", column: "owner_id"
end
::text AND response_hmac::text ~ '^[0-9a-f]{64}
    t.bigint "ai_dialogue_policy_revision_id"
    t.bigint "ai_dialogue_simulation_event_id"
    t.datetime "acknowledged_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_policy_revision_id"], name: "idx_dialogue_receipt_policy", unique: true
    t.index ["ai_dialogue_simulation_event_id"], name: "idx_dialogue_receipt_event", unique: true
    t.check_constraint "(ai_dialogue_policy_revision_id IS NULL) <> (ai_dialogue_simulation_event_id IS NULL)", name: "dialogue_receipt_exact_source"
  end

  create_table "ai_dialogue_owner_transport_events", force: :cascade do |t|
    t.bigint "ai_dialogue_owner_receipt_id", null: false
    t.integer "sequence", null: false
    t.string "event", limit: 40, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_owner_receipt_id", "sequence"], name: "idx_owner_transport_sequence", unique: true
    t.check_constraint "event::text = ANY (ARRAY['simulate_dispatch'::character varying::text, 'simulate_pre_dispatch_failure'::character varying::text, 'explicit_retry'::character varying::text, 'simulate_transport_acceptance'::character varying::text, 'simulate_definitive_rejection'::character varying::text, 'simulate_timeout'::character varying::text, 'simulate_disconnect'::character varying::text])", name: "owner_transport_event_allowed"
    t.check_constraint "sequence >= 1 AND sequence <= 5", name: "owner_transport_sequence_bound"
  end

  create_table "ai_dialogue_paid_grant_events", force: :cascade do |t|
    t.bigint "ai_dialogue_policy_revision_id", null: false
    t.bigint "activation_event_id", null: false
    t.bigint "previous_event_id"
    t.string "origin", null: false
    t.boolean "granted", null: false
    t.string "provider_model", null: false
    t.string "purpose", null: false
    t.string "profile_fingerprint", limit: 64, null: false
    t.bigint "max_total_ticks", null: false
    t.bigint "max_request_ticks", null: false
    t.integer "max_turns", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_policy_revision_id", "id"], name: "idx_dialogue_paid_grant_history"
    t.index ["ai_dialogue_policy_revision_id"], name: "idx_dialogue_paid_grant_root", unique: true, where: "(previous_event_id IS NULL)"
    t.index ["previous_event_id"], name: "idx_dialogue_paid_grant_successor", unique: true, where: "(previous_event_id IS NOT NULL)"
    t.check_constraint "activation_event_id > 0 AND (previous_event_id IS NULL OR previous_event_id > 0) AND (granted OR previous_event_id IS NOT NULL)", name: "dialogue_paid_grant_identity"
    t.check_constraint "max_request_ticks > 0 AND max_total_ticks >= max_request_ticks AND max_turns > 0 AND profile_fingerprint::text ~ '^[0-9a-f]{64}$'::text", name: "dialogue_paid_grant_bounds"
    t.check_constraint "purpose::text = 'reply_unattended'::text AND provider_model::text = 'grok-4.3'::text AND (origin::text = ANY (ARRAY['test_rehearsal'::character varying::text, 'live_pilot'::character varying::text]))", name: "dialogue_paid_grant_origin"
  end

  create_table "ai_dialogue_policy_revisions", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.integer "revision", null: false
    t.string "mode", limit: 16, null: false
    t.bigint "actor_membership_id"
    t.bigint "peer_membership_id"
    t.bigint "peer_id"
    t.datetime "enabled_at"
    t.bigint "max_spend_ticks"
    t.integer "max_turns"
    t.integer "max_duration_seconds"
    t.integer "goal_revision"
    t.integer "personal_revision"
    t.string "context_fingerprint", limit: 64
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "configuration"
    t.string "publication_origin", limit: 16, default: "unclassified", null: false
    t.index ["room_id", "user_id", "revision"], name: "idx_dialogue_policy_revision", unique: true
    t.index ["room_id"], name: "index_ai_dialogue_policy_revisions_on_room_id"
    t.index ["user_id"], name: "index_ai_dialogue_policy_revisions_on_user_id"
    t.check_constraint "configuration IS NULL OR mode::text <> 'off'::text AND jsonb_typeof(configuration) = 'object'::text", name: "dialogue_policy_configuration_shape"
    t.check_constraint "mode::text = 'off'::text OR actor_membership_id IS NOT NULL AND peer_membership_id IS NOT NULL AND peer_id IS NOT NULL AND peer_id <> user_id AND enabled_at IS NOT NULL AND max_spend_ticks IS NOT NULL AND max_spend_ticks > 0 AND max_turns IS NOT NULL AND max_turns > 0 AND max_duration_seconds IS NOT NULL AND max_duration_seconds > 0 AND goal_revision IS NOT NULL AND goal_revision > 0 AND personal_revision IS NOT NULL AND personal_revision >= 0 AND context_fingerprint IS NOT NULL", name: "dialogue_policy_active_bounds"
    t.check_constraint "publication_origin::text = ANY (ARRAY['unclassified'::character varying::text, 'offline'::character varying::text, 'product_setup'::character varying::text])", name: "dialogue_policy_publication_origin"
    t.check_constraint "revision > 0 AND (mode::text = ANY (ARRAY['off'::character varying::text, 'suggest'::character varying::text, 'auto_limited'::character varying::text, 'autonomous'::character varying::text]))", name: "dialogue_policy_mode_revision"
  end

  create_table "ai_dialogue_provider_profiles", force: :cascade do |t|
    t.string "provider", null: false
    t.string "model", null: false
    t.string "verification_origin", null: false
    t.string "credential_fingerprint", limit: 64, null: false
    t.string "provider_api_key_id", null: false
    t.string "provider_user_id", null: false
    t.string "provider_team_id", null: false
    t.string "zdr_status", null: false
    t.jsonb "api_key_acls", null: false
    t.string "model_catalog_id", null: false
    t.jsonb "model_aliases", null: false
    t.string "model_fingerprint", null: false
    t.jsonb "model_input_modalities", null: false
    t.jsonb "model_output_modalities", null: false
    t.jsonb "model_pricing", null: false
    t.string "model_catalog_fingerprint", limit: 64, null: false
    t.string "profile_fingerprint", limit: 64, null: false
    t.datetime "verified_at", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["credential_fingerprint", "id"], name: "idx_dialogue_provider_profile_credential"
    t.index ["profile_fingerprint"], name: "idx_dialogue_provider_profile_fingerprint", unique: true
    t.index ["provider_team_id", "provider_api_key_id"], name: "idx_dialogue_provider_profile_account"
    t.check_constraint "credential_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND model_catalog_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND profile_fingerprint::text ~ '^[0-9a-f]{64}$'::text", name: "dialogue_provider_profile_fingerprints"
    t.check_constraint "jsonb_typeof(api_key_acls) = 'array'::text AND jsonb_typeof(model_aliases) = 'array'::text AND jsonb_typeof(model_input_modalities) = 'array'::text AND jsonb_typeof(model_output_modalities) = 'array'::text AND jsonb_typeof(model_pricing) = 'object'::text", name: "dialogue_provider_profile_snapshot_shape"
    t.check_constraint "length(provider_api_key_id::text) >= 1 AND length(provider_api_key_id::text) <= 128 AND length(provider_user_id::text) >= 1 AND length(provider_user_id::text) <= 128 AND length(provider_team_id::text) >= 1 AND length(provider_team_id::text) <= 128 AND length(model_catalog_id::text) >= 1 AND length(model_catalog_id::text) <= 128 AND length(model_fingerprint::text) >= 1 AND length(model_fingerprint::text) <= 128", name: "dialogue_provider_profile_identifiers"
    t.check_constraint "provider::text = 'xai'::text AND model::text = 'grok-4.3'::text AND (verification_origin::text = ANY (ARRAY['live_api'::character varying::text, 'test_fixture'::character varying::text]))", name: "dialogue_provider_profile_identity"
    t.check_constraint "verified_at < expires_at", name: "dialogue_provider_profile_expiry"
    t.check_constraint "zdr_status::text = ANY (ARRAY['zdr'::character varying::text, 'no_zdr'::character varying::text])", name: "dialogue_provider_profile_zdr"
  end

  create_table "ai_dialogue_simulation_events", force: :cascade do |t|
    t.bigint "ai_dialogue_simulation_id", null: false
    t.integer "sequence", null: false
    t.string "event", limit: 32, null: false
    t.string "state", limit: 32, null: false
    t.string "reason", limit: 32
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "product_evidence_fingerprint", limit: 64
    t.index ["ai_dialogue_simulation_id", "sequence"], name: "idx_dialogue_simulation_sequence", unique: true
    t.check_constraint "(state::text = ANY (ARRAY['paused'::character varying::text, 'escalated'::character varying::text, 'failed'::character varying::text])) AND reason IS NOT NULL OR (state::text <> ALL (ARRAY['paused'::character varying::text, 'escalated'::character varying::text, 'failed'::character varying::text])) AND reason IS NULL", name: "dialogue_simulation_stop_reason"
    t.check_constraint "product_evidence_fingerprint IS NULL OR product_evidence_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND sequence = 5 AND (event::text = 'plan_suggestion'::text AND state::text = 'awaiting_approval'::text OR event::text = 'escalate'::text AND state::text = 'escalated'::text)", name: "dialogue_product_result_evidence"
    t.check_constraint "sequence >= 1 AND sequence <= 8", name: "dialogue_simulation_sequence"
    t.check_constraint "state::text = ANY (ARRAY['eligible'::character varying::text, 'queue_planned'::character varying::text, 'context_planned'::character varying::text, 'policy_checked'::character varying::text, 'awaiting_approval'::character varying::text, 'generation_planned'::character varying::text, 'validation_pending'::character varying::text, 'validated'::character varying::text, 'simulation_completed'::character varying::text, 'paused'::character varying::text, 'escalated'::character varying::text, 'failed'::character varying::text])", name: "dialogue_simulation_state"
  end

  create_table "ai_dialogue_simulations", force: :cascade do |t|
    t.bigint "ai_dialogue_policy_revision_id", null: false
    t.bigint "source_message_id", null: false
    t.bigint "consent_event_id", null: false
    t.integer "machine_version", null: false
    t.string "script_sha256", limit: 64, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source_version", limit: 27
    t.bigint "activation_event_id"
    t.index ["ai_dialogue_policy_revision_id", "source_message_id"], name: "idx_dialogue_simulation_source", unique: true
    t.check_constraint "activation_event_id IS NULL OR activation_event_id > 0 AND source_version IS NOT NULL", name: "dialogue_simulation_activation_identity"
    t.check_constraint "source_message_id > 0 AND consent_event_id > 0 AND machine_version > 0 AND script_sha256::text ~ '^[0-9a-f]{64}$'::text", name: "dialogue_simulation_identity"
    t.check_constraint "source_version IS NULL OR char_length(source_version::text) = 27", name: "dialogue_simulation_source_version"
  end

  create_table "ai_evidence_review_events", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "message_id", null: false
    t.bigint "reviewer_id", null: false
    t.string "source_version_sha256", limit: 64, null: false
    t.string "stance", limit: 20, null: false
    t.string "request_key", limit: 36, null: false
    t.datetime "created_at", null: false
    t.index ["message_id"], name: "index_ai_evidence_review_events_on_message_id"
    t.index ["reviewer_id", "request_key"], name: "index_ai_evidence_reviews_idempotency", unique: true
    t.index ["reviewer_id"], name: "index_ai_evidence_review_events_on_reviewer_id"
    t.index ["room_id", "message_id", "reviewer_id", "id"], name: "index_ai_evidence_reviews_latest"
    t.index ["room_id"], name: "index_ai_evidence_review_events_on_room_id"
    t.check_constraint "length(source_version_sha256::text) = 64", name: "ai_evidence_reviews_version_length"
    t.check_constraint "stance::text = ANY (ARRAY['acknowledged'::character varying::text, 'disputed'::character varying::text, 'withdrawn'::character varying::text])", name: "ai_evidence_reviews_allowed_stance"
  end

  create_table "ai_knowledge_assets", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "owner_id", null: false
    t.bigint "shared_membership_id"
    t.text "body", null: false
    t.string "body_sha256", limit: 64, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["owner_id"], name: "index_ai_knowledge_assets_on_owner_id"
    t.index ["room_id"], name: "index_ai_knowledge_assets_on_room_id"
    t.index ["shared_membership_id"], name: "index_ai_knowledge_assets_on_shared_membership_id"
    t.check_constraint "char_length(body) >= 1 AND char_length(body) <= 2400 AND octet_length(body) <= 9600", name: "knowledge_assets_body_bounds"
    t.check_constraint "lock_version >= 0", name: "knowledge_assets_nonnegative_lock"
  end

  create_table "ai_personal_enablements", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.boolean "enabled", null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_ai_personal_enablements_on_user_id", unique: true
    t.check_constraint "lock_version >= 0", name: "ai_personal_enablements_nonnegative_lock"
  end

  create_table "ai_room_context_consents", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.datetime "granted_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id", "user_id"], name: "index_ai_room_context_consents_unique_member", unique: true
    t.index ["room_id"], name: "index_ai_room_context_consents_on_room_id"
    t.index ["user_id"], name: "index_ai_room_context_consents_on_user_id"
  end

  create_table "ai_room_custom_writing_preferences", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.string "writing_style", limit: 48, null: false
    t.string "language", limit: 8, null: false
    t.string "tone", limit: 24, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_ai_room_custom_writing_preferences_on_room_id"
    t.index ["user_id", "room_id"], name: "index_ai_room_custom_writing_preferences_member_scope", unique: true
    t.index ["user_id"], name: "index_ai_room_custom_writing_preferences_on_user_id"
    t.check_constraint "lock_version >= 0", name: "custom_writing_preferences_nonnegative_lock"
  end

  create_table "ai_room_shared_writing_preferences", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "editor_id"
    t.string "profile_id", limit: 24
    t.string "writing_style", limit: 48, null: false
    t.string "language", limit: 8, null: false
    t.string "tone", limit: 24, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["editor_id"], name: "index_ai_room_shared_writing_preferences_on_editor_id"
    t.index ["room_id"], name: "index_ai_room_shared_writing_preferences_on_room_id", unique: true
    t.check_constraint "lock_version >= 0", name: "shared_writing_preferences_nonnegative_lock"
  end

  create_table "ai_room_writing_preferences", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.string "profile_id", limit: 24
    t.string "writing_style", limit: 48, default: "polish_clarity", null: false
    t.string "language", limit: 8, default: "auto", null: false
    t.string "tone", limit: 24, default: "neutral", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_ai_room_writing_preferences_on_room_id"
    t.index ["user_id", "room_id"], name: "index_ai_room_writing_preferences_member_scope", unique: true
    t.index ["user_id"], name: "index_ai_room_writing_preferences_on_user_id"
  end

  create_table "ai_usage_reservations", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.string "request_key_hash", limit: 64, null: false
    t.string "purpose", limit: 36, null: false
    t.string "state", limit: 16, default: "reserved", null: false
    t.bigint "reserved_ticks", null: false
    t.bigint "allocated_ticks", null: false
    t.bigint "actual_ticks"
    t.date "day_utc", null: false
    t.date "month_utc", null: false
    t.datetime "uncertain_at"
    t.datetime "settled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "operation_fingerprint", limit: 64
    t.bigint "dialogue_simulation_id"
    t.string "product_evidence_fingerprint", limit: 64
    t.datetime "product_test_dispatch_intent_at"
    t.bigint "live_paid_grant_event_id"
    t.datetime "live_dispatch_intent_at"
    t.string "live_dispatch_request_hmac", limit: 64
    t.string "live_dispatch_evidence_fingerprint", limit: 64
    t.datetime "live_response_observed_at"
    t.string "live_response_origin", limit: 20
    t.string "live_response_status", limit: 48
    t.string "live_response_receipt_hmac", limit: 64
    t.string "live_provider_response_id_hmac", limit: 64
    t.string "live_structured_response_hmac", limit: 64
    t.bigint "live_response_input_tokens"
    t.bigint "live_response_output_tokens"
    t.bigint "live_response_cost_ticks"
    t.string "live_tls_peer_sha256", limit: 64
    t.string "live_tls_body_hmac", limit: 64
    t.string "live_tls_exchange_hmac", limit: 64
    t.string "live_response_retention", limit: 8
    t.index ["dialogue_simulation_id"], name: "idx_usage_dialogue_simulation", unique: true, where: "(dialogue_simulation_id IS NOT NULL)"
    t.index ["live_paid_grant_event_id"], name: "idx_usage_live_paid_grant", where: "(live_paid_grant_event_id IS NOT NULL)"
    t.index ["live_provider_response_id_hmac"], name: "idx_usage_unique_native_response", unique: true, where: "(((live_response_origin)::text = 'http_observed'::text) AND (live_provider_response_id_hmac IS NOT NULL))"
    t.index ["month_utc"], name: "index_ai_usage_reservations_global_month"
    t.index ["request_key_hash"], name: "index_ai_usage_reservations_unique_request", unique: true
    t.index ["room_id", "month_utc"], name: "index_ai_usage_reservations_room_month"
    t.index ["room_id"], name: "index_ai_usage_reservations_on_room_id"
    t.index ["user_id", "day_utc"], name: "index_ai_usage_reservations_user_day"
    t.index ["user_id", "month_utc"], name: "index_ai_usage_reservations_user_month"
    t.index ["user_id", "operation_fingerprint", "created_at"], name: "index_ai_usage_reservations_operation_cooldown"
    t.index ["user_id"], name: "index_ai_usage_reservations_on_user_id"
    t.check_constraint "dialogue_simulation_id IS NULL OR dialogue_simulation_id > 0 AND purpose::text = 'reply_unattended'::text AND operation_fingerprint IS NOT NULL", name: "usage_dialogue_attribution"
    t.check_constraint "live_dispatch_intent_at IS NULL AND live_dispatch_request_hmac IS NULL AND live_dispatch_evidence_fingerprint IS NULL OR live_dispatch_intent_at IS NOT NULL AND live_dispatch_request_hmac IS NOT NULL AND live_dispatch_evidence_fingerprint IS NOT NULL AND live_paid_grant_event_id IS NOT NULL AND live_dispatch_request_hmac::text ~ '^[0-9a-f]{64}$'::text AND live_dispatch_evidence_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND uncertain_at IS NOT NULL AND live_dispatch_intent_at = uncertain_at AND live_dispatch_intent_at >= created_at AND (state::text = 'uncertain'::text AND actual_ticks IS NULL AND settled_at IS NULL AND allocated_ticks = reserved_ticks OR state::text = 'settled'::text AND live_response_observed_at IS NOT NULL AND live_response_origin::text = 'http_observed'::text AND live_tls_exchange_hmac IS NOT NULL AND live_response_cost_ticks IS NOT NULL AND live_response_cost_ticks > 0 AND actual_ticks IS NOT NULL AND actual_ticks = live_response_cost_ticks AND allocated_ticks = actual_ticks AND settled_at IS NOT NULL AND settled_at >= live_response_observed_at)", name: "usage_live_dispatch_intent"
    t.check_constraint "live_paid_grant_event_id IS NULL OR live_paid_grant_event_id > 0 AND dialogue_simulation_id IS NOT NULL AND product_evidence_fingerprint IS NULL AND product_test_dispatch_intent_at IS NULL", name: "usage_live_paid_grant_binding"
    t.check_constraint "live_response_observed_at IS NULL AND live_response_origin IS NULL AND live_response_status IS NULL AND live_response_receipt_hmac IS NULL AND live_provider_response_id_hmac IS NULL AND live_structured_response_hmac IS NULL AND live_response_input_tokens IS NULL AND live_response_output_tokens IS NULL AND live_response_cost_ticks IS NULL OR live_response_observed_at IS NOT NULL AND live_response_origin IS NOT NULL AND live_response_status IS NOT NULL AND live_response_receipt_hmac IS NOT NULL AND live_response_input_tokens IS NOT NULL AND live_response_output_tokens IS NOT NULL AND live_response_cost_ticks IS NOT NULL AND live_dispatch_intent_at IS NOT NULL AND live_response_observed_at >= live_dispatch_intent_at AND live_response_origin::text ~ '^(fixture_transport|http_observed)$'::text AND live_response_status::text ~ '^(structure_observed|reported_output_exceeds_request|reported_cost_exceeds_reservation|invalid_structured_output)$'::text AND live_response_receipt_hmac::text ~ '^[0-9a-f]{64}$'::text AND (live_provider_response_id_hmac IS NULL OR live_provider_response_id_hmac::text ~ '^[0-9a-f]{64}$'::text) AND (live_structured_response_hmac IS NULL OR live_structured_response_hmac::text ~ '^[0-9a-f]{64}$'::text) AND (live_response_status::text = 'structure_observed'::text AND live_structured_response_hmac IS NOT NULL OR live_response_status::text <> 'structure_observed'::text AND live_structured_response_hmac IS NULL) AND live_response_input_tokens > 0 AND live_response_output_tokens > 0 AND live_response_cost_ticks >= 0", name: "usage_live_response_observation"
    t.check_constraint "live_response_retention IS NULL OR live_tls_exchange_hmac IS NOT NULL AND live_response_origin IS NOT NULL AND live_response_origin::text = 'http_observed'::text AND (live_response_retention::text = ANY (ARRAY['enabled'::character varying, 'disabled'::character varying, 'missing'::character varying, 'invalid'::character varying]::text[]))", name: "usage_live_response_retention"
    t.check_constraint "live_tls_peer_sha256 IS NULL AND live_tls_body_hmac IS NULL AND live_tls_exchange_hmac IS NULL OR live_response_origin IS NOT NULL AND live_response_origin::text = 'http_observed'::text AND live_provider_response_id_hmac IS NOT NULL AND live_tls_peer_sha256 IS NOT NULL AND live_tls_peer_sha256::text ~ '^[0-9a-f]{64}$'::text AND live_tls_body_hmac IS NOT NULL AND live_tls_body_hmac::text ~ '^[0-9a-f]{64}$'::text AND live_tls_exchange_hmac IS NOT NULL AND live_tls_exchange_hmac::text ~ '^[0-9a-f]{64}$'::text", name: "usage_live_tls_evidence"
    t.check_constraint "product_evidence_fingerprint IS NULL OR product_evidence_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND dialogue_simulation_id IS NOT NULL AND dialogue_simulation_id > 0 AND purpose::text = 'reply_unattended'::text AND operation_fingerprint IS NOT NULL", name: "usage_product_evidence_binding"
    t.check_constraint "product_test_dispatch_intent_at IS NULL OR product_evidence_fingerprint IS NOT NULL AND state::text = 'uncertain'::text AND uncertain_at IS NOT NULL AND product_test_dispatch_intent_at = uncertain_at AND actual_ticks IS NULL AND settled_at IS NULL AND allocated_ticks = reserved_ticks AND product_test_dispatch_intent_at >= created_at", name: "usage_product_test_dispatch_intent"
    t.check_constraint "reserved_ticks > 0 AND allocated_ticks >= 0 AND (actual_ticks IS NULL OR actual_ticks >= 0)", name: "ai_usage_reservations_nonnegative_ticks"
  end

  create_table "conversation_notification_preferences", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.boolean "muted", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_conversation_notification_preferences_on_room_id"
    t.index ["user_id", "room_id"], name: "index_conversation_notification_preferences_unique", unique: true
    t.index ["user_id"], name: "index_conversation_notification_preferences_on_user_id"
  end

  create_table "conversation_read_states", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.bigint "last_read_message_id", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_conversation_read_states_on_room_id"
    t.index ["user_id", "room_id"], name: "index_conversation_read_states_on_user_and_room", unique: true
    t.index ["user_id"], name: "index_conversation_read_states_on_user_id"
    t.check_constraint "last_read_message_id >= 0", name: "conversation_read_states_nonnegative_cursor"
  end

  create_table "joinables", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_joinables_on_room_id"
    t.index ["user_id", "room_id"], name: "index_joinables_on_user_and_room_unique", unique: true
    t.index ["user_id"], name: "index_joinables_on_user_id"
  end

  create_table "message_reactions", force: :cascade do |t|
    t.bigint "message_id", null: false
    t.bigint "user_id", null: false
    t.string "emoji", limit: 16, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id", "user_id", "emoji"], name: "index_message_reactions_on_message_user_emoji", unique: true
    t.index ["message_id"], name: "index_message_reactions_on_message_id"
    t.index ["user_id"], name: "index_message_reactions_on_user_id"
  end

  create_table "messages", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.text "body"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "reply_to_id"
    t.boolean "ai_assisted", default: false, null: false
    t.string "origin", limit: 32
    t.index ["reply_to_id"], name: "index_messages_on_reply_to_id"
    t.index ["room_id", "created_at"], name: "index_messages_on_room_id_and_created_at"
    t.index ["room_id"], name: "index_messages_on_room_id"
    t.index ["user_id"], name: "index_messages_on_user_id"
    t.check_constraint "origin IS NULL OR origin::text = 'manual'::text AND ai_assisted = false OR (origin::text = ANY (ARRAY['ai_edited'::character varying::text, 'ai_generated'::character varying::text, 'ai_assisted_legacy'::character varying::text, 'synthetic'::character varying::text])) AND ai_assisted = true", name: "messages_origin_consistent"
  end

  create_table "notifications", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.bigint "message_id", null: false
    t.string "event_key", limit: 96, null: false
    t.string "kind", limit: 32, default: "new_message", null: false
    t.datetime "read_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id"], name: "index_notifications_on_message_id"
    t.index ["room_id"], name: "index_notifications_on_room_id"
    t.index ["user_id", "event_key"], name: "index_notifications_user_event_key", unique: true
    t.index ["user_id", "read_at", "created_at"], name: "index_notifications_user_unread_recent"
    t.index ["user_id", "room_id", "message_id"], name: "index_notifications_user_room_message"
    t.index ["user_id"], name: "index_notifications_on_user_id"
    t.check_constraint "kind::text = 'new_message'::text", name: "notifications_supported_kind"
  end

  create_table "participants", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "group_role", limit: 16
    t.index ["room_id"], name: "index_participants_on_room_id"
    t.index ["user_id", "room_id"], name: "index_participants_on_user_and_room_unique", unique: true
    t.index ["user_id"], name: "index_participants_on_user_id"
    t.check_constraint "group_role IS NULL OR (group_role::text = ANY (ARRAY['owner'::character varying::text, 'member'::character varying::text]))", name: "participants_supported_group_role"
  end

  create_table "private_group_invitations", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.bigint "invited_by_id", null: false
    t.string "status", limit: 16, default: "pending", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["invited_by_id"], name: "index_private_group_invitations_on_invited_by_id"
    t.index ["room_id", "user_id"], name: "index_group_invitations_room_user", unique: true
    t.index ["room_id"], name: "index_private_group_invitations_on_room_id"
    t.index ["user_id", "status", "created_at"], name: "index_group_invitations_inbox"
    t.index ["user_id"], name: "index_private_group_invitations_on_user_id"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'accepted'::character varying::text, 'declined'::character varying::text, 'revoked'::character varying::text])", name: "group_invitations_supported_status"
  end

  create_table "revoked_login_sessions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "session_digest", limit: 64, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["session_digest"], name: "index_revoked_login_sessions_on_session_digest", unique: true
    t.index ["user_id"], name: "index_revoked_login_sessions_on_user_id"
  end

  create_table "room_ai_instruction_revisions", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "editor_id"
    t.integer "revision_number", null: false
    t.text "content", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["editor_id"], name: "index_room_ai_instruction_revisions_on_editor_id"
    t.index ["room_id", "revision_number"], name: "index_room_ai_instructions_unique_revision", unique: true
    t.index ["room_id"], name: "index_room_ai_instruction_revisions_on_room_id"
  end

  create_table "rooms", force: :cascade do |t|
    t.string "name"
    t.boolean "is_private", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "last_message_at"
    t.string "kind", limit: 32
    t.bigint "owner_id"
    t.index ["kind"], name: "index_rooms_on_kind"
    t.index ["name"], name: "index_rooms_on_name", unique: true
    t.check_constraint "kind IS NULL OR (kind::text = ANY (ARRAY['public_room'::character varying::text, 'direct_message'::character varying::text, 'private_group'::character varying::text]))", name: "rooms_supported_kind"
    t.check_constraint "kind::text IS DISTINCT FROM 'private_group'::text OR is_private = true AND owner_id IS NOT NULL", name: "private_group_requires_owner"
  end

  create_table "users", force: :cascade do |t|
    t.string "email", default: "", null: false
    t.string "avatar"
    t.string "encrypted_password", default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at"
    t.datetime "remember_created_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "status", default: 0
    t.integer "role"
    t.integer "current_room"
    t.boolean "share_presence", default: true, null: false
    t.string "display_name", limit: 48
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "ai_account_writing_preferences", "users"
  add_foreign_key "ai_conversation_goals", "rooms"
  add_foreign_key "ai_conversation_goals", "users"
  add_foreign_key "ai_deliverable_revisions", "ai_deliverables"
  add_foreign_key "ai_deliverable_revisions", "users", column: "author_id"
  add_foreign_key "ai_deliverables", "rooms"
  add_foreign_key "ai_deliverables", "users", column: "owner_id"
  add_foreign_key "ai_dialogue_consent_events", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_consent_events", "users", on_delete: :cascade
  add_foreign_key "ai_dialogue_intake_activation_events", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_owner_receipts", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_owner_receipts", "ai_dialogue_simulation_events", on_delete: :cascade
  add_foreign_key "ai_dialogue_owner_transport_events", "ai_dialogue_owner_receipts", on_delete: :cascade
  add_foreign_key "ai_dialogue_paid_grant_events", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_policy_revisions", "rooms", on_delete: :cascade
  add_foreign_key "ai_dialogue_policy_revisions", "users", on_delete: :cascade
  add_foreign_key "ai_dialogue_simulation_events", "ai_dialogue_simulations", on_delete: :cascade
  add_foreign_key "ai_dialogue_simulations", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_evidence_review_events", "messages"
  add_foreign_key "ai_evidence_review_events", "rooms"
  add_foreign_key "ai_evidence_review_events", "users", column: "reviewer_id"
  add_foreign_key "ai_knowledge_assets", "participants", column: "shared_membership_id", on_delete: :nullify
  add_foreign_key "ai_knowledge_assets", "rooms", on_delete: :cascade
  add_foreign_key "ai_knowledge_assets", "users", column: "owner_id", on_delete: :cascade
  add_foreign_key "ai_personal_enablements", "users", on_delete: :cascade
  add_foreign_key "ai_room_context_consents", "rooms"
  add_foreign_key "ai_room_context_consents", "users"
  add_foreign_key "ai_room_custom_writing_preferences", "rooms", on_delete: :cascade
  add_foreign_key "ai_room_custom_writing_preferences", "users", on_delete: :cascade
  add_foreign_key "ai_room_shared_writing_preferences", "rooms", on_delete: :cascade
  add_foreign_key "ai_room_shared_writing_preferences", "users", column: "editor_id", on_delete: :nullify
  add_foreign_key "ai_room_writing_preferences", "rooms"
  add_foreign_key "ai_room_writing_preferences", "users"
  add_foreign_key "ai_usage_reservations", "rooms"
  add_foreign_key "ai_usage_reservations", "users"
  add_foreign_key "conversation_notification_preferences", "rooms", on_delete: :cascade
  add_foreign_key "conversation_notification_preferences", "users", on_delete: :cascade
  add_foreign_key "conversation_read_states", "rooms", on_delete: :cascade
  add_foreign_key "conversation_read_states", "users", on_delete: :cascade
  add_foreign_key "joinables", "rooms"
  add_foreign_key "joinables", "users"
  add_foreign_key "message_reactions", "messages", on_delete: :cascade
  add_foreign_key "message_reactions", "users", on_delete: :cascade
  add_foreign_key "messages", "messages", column: "reply_to_id", on_delete: :nullify
  add_foreign_key "messages", "rooms"
  add_foreign_key "messages", "users"
  add_foreign_key "notifications", "messages", on_delete: :cascade
  add_foreign_key "notifications", "rooms", on_delete: :cascade
  add_foreign_key "notifications", "users", on_delete: :cascade
  add_foreign_key "participants", "rooms"
  add_foreign_key "participants", "users"
  add_foreign_key "private_group_invitations", "rooms", on_delete: :cascade
  add_foreign_key "private_group_invitations", "users", column: "invited_by_id", on_delete: :cascade
  add_foreign_key "private_group_invitations", "users", on_delete: :cascade
  add_foreign_key "revoked_login_sessions", "users", on_delete: :cascade
  add_foreign_key "room_ai_instruction_revisions", "rooms"
  add_foreign_key "room_ai_instruction_revisions", "users", column: "editor_id"
  add_foreign_key "rooms", "users", column: "owner_id"
end
::text AND request_hmac::text ~ '^[0-9a-f]{64}
    t.bigint "ai_dialogue_policy_revision_id"
    t.bigint "ai_dialogue_simulation_event_id"
    t.datetime "acknowledged_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_policy_revision_id"], name: "idx_dialogue_receipt_policy", unique: true
    t.index ["ai_dialogue_simulation_event_id"], name: "idx_dialogue_receipt_event", unique: true
    t.check_constraint "(ai_dialogue_policy_revision_id IS NULL) <> (ai_dialogue_simulation_event_id IS NULL)", name: "dialogue_receipt_exact_source"
  end

  create_table "ai_dialogue_owner_transport_events", force: :cascade do |t|
    t.bigint "ai_dialogue_owner_receipt_id", null: false
    t.integer "sequence", null: false
    t.string "event", limit: 40, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_owner_receipt_id", "sequence"], name: "idx_owner_transport_sequence", unique: true
    t.check_constraint "event::text = ANY (ARRAY['simulate_dispatch'::character varying::text, 'simulate_pre_dispatch_failure'::character varying::text, 'explicit_retry'::character varying::text, 'simulate_transport_acceptance'::character varying::text, 'simulate_definitive_rejection'::character varying::text, 'simulate_timeout'::character varying::text, 'simulate_disconnect'::character varying::text])", name: "owner_transport_event_allowed"
    t.check_constraint "sequence >= 1 AND sequence <= 5", name: "owner_transport_sequence_bound"
  end

  create_table "ai_dialogue_paid_grant_events", force: :cascade do |t|
    t.bigint "ai_dialogue_policy_revision_id", null: false
    t.bigint "activation_event_id", null: false
    t.bigint "previous_event_id"
    t.string "origin", null: false
    t.boolean "granted", null: false
    t.string "provider_model", null: false
    t.string "purpose", null: false
    t.string "profile_fingerprint", limit: 64, null: false
    t.bigint "max_total_ticks", null: false
    t.bigint "max_request_ticks", null: false
    t.integer "max_turns", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_policy_revision_id", "id"], name: "idx_dialogue_paid_grant_history"
    t.index ["ai_dialogue_policy_revision_id"], name: "idx_dialogue_paid_grant_root", unique: true, where: "(previous_event_id IS NULL)"
    t.index ["previous_event_id"], name: "idx_dialogue_paid_grant_successor", unique: true, where: "(previous_event_id IS NOT NULL)"
    t.check_constraint "activation_event_id > 0 AND (previous_event_id IS NULL OR previous_event_id > 0) AND (granted OR previous_event_id IS NOT NULL)", name: "dialogue_paid_grant_identity"
    t.check_constraint "max_request_ticks > 0 AND max_total_ticks >= max_request_ticks AND max_turns > 0 AND profile_fingerprint::text ~ '^[0-9a-f]{64}$'::text", name: "dialogue_paid_grant_bounds"
    t.check_constraint "purpose::text = 'reply_unattended'::text AND provider_model::text = 'grok-4.3'::text AND (origin::text = ANY (ARRAY['test_rehearsal'::character varying::text, 'live_pilot'::character varying::text]))", name: "dialogue_paid_grant_origin"
  end

  create_table "ai_dialogue_policy_revisions", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.integer "revision", null: false
    t.string "mode", limit: 16, null: false
    t.bigint "actor_membership_id"
    t.bigint "peer_membership_id"
    t.bigint "peer_id"
    t.datetime "enabled_at"
    t.bigint "max_spend_ticks"
    t.integer "max_turns"
    t.integer "max_duration_seconds"
    t.integer "goal_revision"
    t.integer "personal_revision"
    t.string "context_fingerprint", limit: 64
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "configuration"
    t.string "publication_origin", limit: 16, default: "unclassified", null: false
    t.index ["room_id", "user_id", "revision"], name: "idx_dialogue_policy_revision", unique: true
    t.index ["room_id"], name: "index_ai_dialogue_policy_revisions_on_room_id"
    t.index ["user_id"], name: "index_ai_dialogue_policy_revisions_on_user_id"
    t.check_constraint "configuration IS NULL OR mode::text <> 'off'::text AND jsonb_typeof(configuration) = 'object'::text", name: "dialogue_policy_configuration_shape"
    t.check_constraint "mode::text = 'off'::text OR actor_membership_id IS NOT NULL AND peer_membership_id IS NOT NULL AND peer_id IS NOT NULL AND peer_id <> user_id AND enabled_at IS NOT NULL AND max_spend_ticks IS NOT NULL AND max_spend_ticks > 0 AND max_turns IS NOT NULL AND max_turns > 0 AND max_duration_seconds IS NOT NULL AND max_duration_seconds > 0 AND goal_revision IS NOT NULL AND goal_revision > 0 AND personal_revision IS NOT NULL AND personal_revision >= 0 AND context_fingerprint IS NOT NULL", name: "dialogue_policy_active_bounds"
    t.check_constraint "publication_origin::text = ANY (ARRAY['unclassified'::character varying::text, 'offline'::character varying::text, 'product_setup'::character varying::text])", name: "dialogue_policy_publication_origin"
    t.check_constraint "revision > 0 AND (mode::text = ANY (ARRAY['off'::character varying::text, 'suggest'::character varying::text, 'auto_limited'::character varying::text, 'autonomous'::character varying::text]))", name: "dialogue_policy_mode_revision"
  end

  create_table "ai_dialogue_provider_profiles", force: :cascade do |t|
    t.string "provider", null: false
    t.string "model", null: false
    t.string "verification_origin", null: false
    t.string "credential_fingerprint", limit: 64, null: false
    t.string "provider_api_key_id", null: false
    t.string "provider_user_id", null: false
    t.string "provider_team_id", null: false
    t.string "zdr_status", null: false
    t.jsonb "api_key_acls", null: false
    t.string "model_catalog_id", null: false
    t.jsonb "model_aliases", null: false
    t.string "model_fingerprint", null: false
    t.jsonb "model_input_modalities", null: false
    t.jsonb "model_output_modalities", null: false
    t.jsonb "model_pricing", null: false
    t.string "model_catalog_fingerprint", limit: 64, null: false
    t.string "profile_fingerprint", limit: 64, null: false
    t.datetime "verified_at", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["credential_fingerprint", "id"], name: "idx_dialogue_provider_profile_credential"
    t.index ["profile_fingerprint"], name: "idx_dialogue_provider_profile_fingerprint", unique: true
    t.index ["provider_team_id", "provider_api_key_id"], name: "idx_dialogue_provider_profile_account"
    t.check_constraint "credential_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND model_catalog_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND profile_fingerprint::text ~ '^[0-9a-f]{64}$'::text", name: "dialogue_provider_profile_fingerprints"
    t.check_constraint "jsonb_typeof(api_key_acls) = 'array'::text AND jsonb_typeof(model_aliases) = 'array'::text AND jsonb_typeof(model_input_modalities) = 'array'::text AND jsonb_typeof(model_output_modalities) = 'array'::text AND jsonb_typeof(model_pricing) = 'object'::text", name: "dialogue_provider_profile_snapshot_shape"
    t.check_constraint "length(provider_api_key_id::text) >= 1 AND length(provider_api_key_id::text) <= 128 AND length(provider_user_id::text) >= 1 AND length(provider_user_id::text) <= 128 AND length(provider_team_id::text) >= 1 AND length(provider_team_id::text) <= 128 AND length(model_catalog_id::text) >= 1 AND length(model_catalog_id::text) <= 128 AND length(model_fingerprint::text) >= 1 AND length(model_fingerprint::text) <= 128", name: "dialogue_provider_profile_identifiers"
    t.check_constraint "provider::text = 'xai'::text AND model::text = 'grok-4.3'::text AND (verification_origin::text = ANY (ARRAY['live_api'::character varying::text, 'test_fixture'::character varying::text]))", name: "dialogue_provider_profile_identity"
    t.check_constraint "verified_at < expires_at", name: "dialogue_provider_profile_expiry"
    t.check_constraint "zdr_status::text = ANY (ARRAY['zdr'::character varying::text, 'no_zdr'::character varying::text])", name: "dialogue_provider_profile_zdr"
  end

  create_table "ai_dialogue_simulation_events", force: :cascade do |t|
    t.bigint "ai_dialogue_simulation_id", null: false
    t.integer "sequence", null: false
    t.string "event", limit: 32, null: false
    t.string "state", limit: 32, null: false
    t.string "reason", limit: 32
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "product_evidence_fingerprint", limit: 64
    t.index ["ai_dialogue_simulation_id", "sequence"], name: "idx_dialogue_simulation_sequence", unique: true
    t.check_constraint "(state::text = ANY (ARRAY['paused'::character varying::text, 'escalated'::character varying::text, 'failed'::character varying::text])) AND reason IS NOT NULL OR (state::text <> ALL (ARRAY['paused'::character varying::text, 'escalated'::character varying::text, 'failed'::character varying::text])) AND reason IS NULL", name: "dialogue_simulation_stop_reason"
    t.check_constraint "product_evidence_fingerprint IS NULL OR product_evidence_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND sequence = 5 AND (event::text = 'plan_suggestion'::text AND state::text = 'awaiting_approval'::text OR event::text = 'escalate'::text AND state::text = 'escalated'::text)", name: "dialogue_product_result_evidence"
    t.check_constraint "sequence >= 1 AND sequence <= 8", name: "dialogue_simulation_sequence"
    t.check_constraint "state::text = ANY (ARRAY['eligible'::character varying::text, 'queue_planned'::character varying::text, 'context_planned'::character varying::text, 'policy_checked'::character varying::text, 'awaiting_approval'::character varying::text, 'generation_planned'::character varying::text, 'validation_pending'::character varying::text, 'validated'::character varying::text, 'simulation_completed'::character varying::text, 'paused'::character varying::text, 'escalated'::character varying::text, 'failed'::character varying::text])", name: "dialogue_simulation_state"
  end

  create_table "ai_dialogue_simulations", force: :cascade do |t|
    t.bigint "ai_dialogue_policy_revision_id", null: false
    t.bigint "source_message_id", null: false
    t.bigint "consent_event_id", null: false
    t.integer "machine_version", null: false
    t.string "script_sha256", limit: 64, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source_version", limit: 27
    t.bigint "activation_event_id"
    t.index ["ai_dialogue_policy_revision_id", "source_message_id"], name: "idx_dialogue_simulation_source", unique: true
    t.check_constraint "activation_event_id IS NULL OR activation_event_id > 0 AND source_version IS NOT NULL", name: "dialogue_simulation_activation_identity"
    t.check_constraint "source_message_id > 0 AND consent_event_id > 0 AND machine_version > 0 AND script_sha256::text ~ '^[0-9a-f]{64}$'::text", name: "dialogue_simulation_identity"
    t.check_constraint "source_version IS NULL OR char_length(source_version::text) = 27", name: "dialogue_simulation_source_version"
  end

  create_table "ai_evidence_review_events", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "message_id", null: false
    t.bigint "reviewer_id", null: false
    t.string "source_version_sha256", limit: 64, null: false
    t.string "stance", limit: 20, null: false
    t.string "request_key", limit: 36, null: false
    t.datetime "created_at", null: false
    t.index ["message_id"], name: "index_ai_evidence_review_events_on_message_id"
    t.index ["reviewer_id", "request_key"], name: "index_ai_evidence_reviews_idempotency", unique: true
    t.index ["reviewer_id"], name: "index_ai_evidence_review_events_on_reviewer_id"
    t.index ["room_id", "message_id", "reviewer_id", "id"], name: "index_ai_evidence_reviews_latest"
    t.index ["room_id"], name: "index_ai_evidence_review_events_on_room_id"
    t.check_constraint "length(source_version_sha256::text) = 64", name: "ai_evidence_reviews_version_length"
    t.check_constraint "stance::text = ANY (ARRAY['acknowledged'::character varying::text, 'disputed'::character varying::text, 'withdrawn'::character varying::text])", name: "ai_evidence_reviews_allowed_stance"
  end

  create_table "ai_knowledge_assets", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "owner_id", null: false
    t.bigint "shared_membership_id"
    t.text "body", null: false
    t.string "body_sha256", limit: 64, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["owner_id"], name: "index_ai_knowledge_assets_on_owner_id"
    t.index ["room_id"], name: "index_ai_knowledge_assets_on_room_id"
    t.index ["shared_membership_id"], name: "index_ai_knowledge_assets_on_shared_membership_id"
    t.check_constraint "char_length(body) >= 1 AND char_length(body) <= 2400 AND octet_length(body) <= 9600", name: "knowledge_assets_body_bounds"
    t.check_constraint "lock_version >= 0", name: "knowledge_assets_nonnegative_lock"
  end

  create_table "ai_personal_enablements", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.boolean "enabled", null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_ai_personal_enablements_on_user_id", unique: true
    t.check_constraint "lock_version >= 0", name: "ai_personal_enablements_nonnegative_lock"
  end

  create_table "ai_room_context_consents", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.datetime "granted_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id", "user_id"], name: "index_ai_room_context_consents_unique_member", unique: true
    t.index ["room_id"], name: "index_ai_room_context_consents_on_room_id"
    t.index ["user_id"], name: "index_ai_room_context_consents_on_user_id"
  end

  create_table "ai_room_custom_writing_preferences", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.string "writing_style", limit: 48, null: false
    t.string "language", limit: 8, null: false
    t.string "tone", limit: 24, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_ai_room_custom_writing_preferences_on_room_id"
    t.index ["user_id", "room_id"], name: "index_ai_room_custom_writing_preferences_member_scope", unique: true
    t.index ["user_id"], name: "index_ai_room_custom_writing_preferences_on_user_id"
    t.check_constraint "lock_version >= 0", name: "custom_writing_preferences_nonnegative_lock"
  end

  create_table "ai_room_shared_writing_preferences", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "editor_id"
    t.string "profile_id", limit: 24
    t.string "writing_style", limit: 48, null: false
    t.string "language", limit: 8, null: false
    t.string "tone", limit: 24, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["editor_id"], name: "index_ai_room_shared_writing_preferences_on_editor_id"
    t.index ["room_id"], name: "index_ai_room_shared_writing_preferences_on_room_id", unique: true
    t.check_constraint "lock_version >= 0", name: "shared_writing_preferences_nonnegative_lock"
  end

  create_table "ai_room_writing_preferences", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.string "profile_id", limit: 24
    t.string "writing_style", limit: 48, default: "polish_clarity", null: false
    t.string "language", limit: 8, default: "auto", null: false
    t.string "tone", limit: 24, default: "neutral", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_ai_room_writing_preferences_on_room_id"
    t.index ["user_id", "room_id"], name: "index_ai_room_writing_preferences_member_scope", unique: true
    t.index ["user_id"], name: "index_ai_room_writing_preferences_on_user_id"
  end

  create_table "ai_usage_reservations", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.string "request_key_hash", limit: 64, null: false
    t.string "purpose", limit: 36, null: false
    t.string "state", limit: 16, default: "reserved", null: false
    t.bigint "reserved_ticks", null: false
    t.bigint "allocated_ticks", null: false
    t.bigint "actual_ticks"
    t.date "day_utc", null: false
    t.date "month_utc", null: false
    t.datetime "uncertain_at"
    t.datetime "settled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "operation_fingerprint", limit: 64
    t.bigint "dialogue_simulation_id"
    t.string "product_evidence_fingerprint", limit: 64
    t.datetime "product_test_dispatch_intent_at"
    t.bigint "live_paid_grant_event_id"
    t.datetime "live_dispatch_intent_at"
    t.string "live_dispatch_request_hmac", limit: 64
    t.string "live_dispatch_evidence_fingerprint", limit: 64
    t.datetime "live_response_observed_at"
    t.string "live_response_origin", limit: 20
    t.string "live_response_status", limit: 48
    t.string "live_response_receipt_hmac", limit: 64
    t.string "live_provider_response_id_hmac", limit: 64
    t.string "live_structured_response_hmac", limit: 64
    t.bigint "live_response_input_tokens"
    t.bigint "live_response_output_tokens"
    t.bigint "live_response_cost_ticks"
    t.string "live_tls_peer_sha256", limit: 64
    t.string "live_tls_body_hmac", limit: 64
    t.string "live_tls_exchange_hmac", limit: 64
    t.string "live_response_retention", limit: 8
    t.index ["dialogue_simulation_id"], name: "idx_usage_dialogue_simulation", unique: true, where: "(dialogue_simulation_id IS NOT NULL)"
    t.index ["live_paid_grant_event_id"], name: "idx_usage_live_paid_grant", where: "(live_paid_grant_event_id IS NOT NULL)"
    t.index ["live_provider_response_id_hmac"], name: "idx_usage_unique_native_response", unique: true, where: "(((live_response_origin)::text = 'http_observed'::text) AND (live_provider_response_id_hmac IS NOT NULL))"
    t.index ["month_utc"], name: "index_ai_usage_reservations_global_month"
    t.index ["request_key_hash"], name: "index_ai_usage_reservations_unique_request", unique: true
    t.index ["room_id", "month_utc"], name: "index_ai_usage_reservations_room_month"
    t.index ["room_id"], name: "index_ai_usage_reservations_on_room_id"
    t.index ["user_id", "day_utc"], name: "index_ai_usage_reservations_user_day"
    t.index ["user_id", "month_utc"], name: "index_ai_usage_reservations_user_month"
    t.index ["user_id", "operation_fingerprint", "created_at"], name: "index_ai_usage_reservations_operation_cooldown"
    t.index ["user_id"], name: "index_ai_usage_reservations_on_user_id"
    t.check_constraint "dialogue_simulation_id IS NULL OR dialogue_simulation_id > 0 AND purpose::text = 'reply_unattended'::text AND operation_fingerprint IS NOT NULL", name: "usage_dialogue_attribution"
    t.check_constraint "live_dispatch_intent_at IS NULL AND live_dispatch_request_hmac IS NULL AND live_dispatch_evidence_fingerprint IS NULL OR live_dispatch_intent_at IS NOT NULL AND live_dispatch_request_hmac IS NOT NULL AND live_dispatch_evidence_fingerprint IS NOT NULL AND live_paid_grant_event_id IS NOT NULL AND live_dispatch_request_hmac::text ~ '^[0-9a-f]{64}$'::text AND live_dispatch_evidence_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND uncertain_at IS NOT NULL AND live_dispatch_intent_at = uncertain_at AND live_dispatch_intent_at >= created_at AND (state::text = 'uncertain'::text AND actual_ticks IS NULL AND settled_at IS NULL AND allocated_ticks = reserved_ticks OR state::text = 'settled'::text AND live_response_observed_at IS NOT NULL AND live_response_origin::text = 'http_observed'::text AND live_tls_exchange_hmac IS NOT NULL AND live_response_cost_ticks IS NOT NULL AND live_response_cost_ticks > 0 AND actual_ticks IS NOT NULL AND actual_ticks = live_response_cost_ticks AND allocated_ticks = actual_ticks AND settled_at IS NOT NULL AND settled_at >= live_response_observed_at)", name: "usage_live_dispatch_intent"
    t.check_constraint "live_paid_grant_event_id IS NULL OR live_paid_grant_event_id > 0 AND dialogue_simulation_id IS NOT NULL AND product_evidence_fingerprint IS NULL AND product_test_dispatch_intent_at IS NULL", name: "usage_live_paid_grant_binding"
    t.check_constraint "live_response_observed_at IS NULL AND live_response_origin IS NULL AND live_response_status IS NULL AND live_response_receipt_hmac IS NULL AND live_provider_response_id_hmac IS NULL AND live_structured_response_hmac IS NULL AND live_response_input_tokens IS NULL AND live_response_output_tokens IS NULL AND live_response_cost_ticks IS NULL OR live_response_observed_at IS NOT NULL AND live_response_origin IS NOT NULL AND live_response_status IS NOT NULL AND live_response_receipt_hmac IS NOT NULL AND live_response_input_tokens IS NOT NULL AND live_response_output_tokens IS NOT NULL AND live_response_cost_ticks IS NOT NULL AND live_dispatch_intent_at IS NOT NULL AND live_response_observed_at >= live_dispatch_intent_at AND live_response_origin::text ~ '^(fixture_transport|http_observed)$'::text AND live_response_status::text ~ '^(structure_observed|reported_output_exceeds_request|reported_cost_exceeds_reservation|invalid_structured_output)$'::text AND live_response_receipt_hmac::text ~ '^[0-9a-f]{64}$'::text AND (live_provider_response_id_hmac IS NULL OR live_provider_response_id_hmac::text ~ '^[0-9a-f]{64}$'::text) AND (live_structured_response_hmac IS NULL OR live_structured_response_hmac::text ~ '^[0-9a-f]{64}$'::text) AND (live_response_status::text = 'structure_observed'::text AND live_structured_response_hmac IS NOT NULL OR live_response_status::text <> 'structure_observed'::text AND live_structured_response_hmac IS NULL) AND live_response_input_tokens > 0 AND live_response_output_tokens > 0 AND live_response_cost_ticks >= 0", name: "usage_live_response_observation"
    t.check_constraint "live_response_retention IS NULL OR live_tls_exchange_hmac IS NOT NULL AND live_response_origin IS NOT NULL AND live_response_origin::text = 'http_observed'::text AND (live_response_retention::text = ANY (ARRAY['enabled'::character varying, 'disabled'::character varying, 'missing'::character varying, 'invalid'::character varying]::text[]))", name: "usage_live_response_retention"
    t.check_constraint "live_tls_peer_sha256 IS NULL AND live_tls_body_hmac IS NULL AND live_tls_exchange_hmac IS NULL OR live_response_origin IS NOT NULL AND live_response_origin::text = 'http_observed'::text AND live_provider_response_id_hmac IS NOT NULL AND live_tls_peer_sha256 IS NOT NULL AND live_tls_peer_sha256::text ~ '^[0-9a-f]{64}$'::text AND live_tls_body_hmac IS NOT NULL AND live_tls_body_hmac::text ~ '^[0-9a-f]{64}$'::text AND live_tls_exchange_hmac IS NOT NULL AND live_tls_exchange_hmac::text ~ '^[0-9a-f]{64}$'::text", name: "usage_live_tls_evidence"
    t.check_constraint "product_evidence_fingerprint IS NULL OR product_evidence_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND dialogue_simulation_id IS NOT NULL AND dialogue_simulation_id > 0 AND purpose::text = 'reply_unattended'::text AND operation_fingerprint IS NOT NULL", name: "usage_product_evidence_binding"
    t.check_constraint "product_test_dispatch_intent_at IS NULL OR product_evidence_fingerprint IS NOT NULL AND state::text = 'uncertain'::text AND uncertain_at IS NOT NULL AND product_test_dispatch_intent_at = uncertain_at AND actual_ticks IS NULL AND settled_at IS NULL AND allocated_ticks = reserved_ticks AND product_test_dispatch_intent_at >= created_at", name: "usage_product_test_dispatch_intent"
    t.check_constraint "reserved_ticks > 0 AND allocated_ticks >= 0 AND (actual_ticks IS NULL OR actual_ticks >= 0)", name: "ai_usage_reservations_nonnegative_ticks"
  end

  create_table "conversation_notification_preferences", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.boolean "muted", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_conversation_notification_preferences_on_room_id"
    t.index ["user_id", "room_id"], name: "index_conversation_notification_preferences_unique", unique: true
    t.index ["user_id"], name: "index_conversation_notification_preferences_on_user_id"
  end

  create_table "conversation_read_states", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.bigint "last_read_message_id", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_conversation_read_states_on_room_id"
    t.index ["user_id", "room_id"], name: "index_conversation_read_states_on_user_and_room", unique: true
    t.index ["user_id"], name: "index_conversation_read_states_on_user_id"
    t.check_constraint "last_read_message_id >= 0", name: "conversation_read_states_nonnegative_cursor"
  end

  create_table "joinables", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_joinables_on_room_id"
    t.index ["user_id", "room_id"], name: "index_joinables_on_user_and_room_unique", unique: true
    t.index ["user_id"], name: "index_joinables_on_user_id"
  end

  create_table "message_reactions", force: :cascade do |t|
    t.bigint "message_id", null: false
    t.bigint "user_id", null: false
    t.string "emoji", limit: 16, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id", "user_id", "emoji"], name: "index_message_reactions_on_message_user_emoji", unique: true
    t.index ["message_id"], name: "index_message_reactions_on_message_id"
    t.index ["user_id"], name: "index_message_reactions_on_user_id"
  end

  create_table "messages", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.text "body"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "reply_to_id"
    t.boolean "ai_assisted", default: false, null: false
    t.string "origin", limit: 32
    t.index ["reply_to_id"], name: "index_messages_on_reply_to_id"
    t.index ["room_id", "created_at"], name: "index_messages_on_room_id_and_created_at"
    t.index ["room_id"], name: "index_messages_on_room_id"
    t.index ["user_id"], name: "index_messages_on_user_id"
    t.check_constraint "origin IS NULL OR origin::text = 'manual'::text AND ai_assisted = false OR (origin::text = ANY (ARRAY['ai_edited'::character varying::text, 'ai_generated'::character varying::text, 'ai_assisted_legacy'::character varying::text, 'synthetic'::character varying::text])) AND ai_assisted = true", name: "messages_origin_consistent"
  end

  create_table "notifications", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.bigint "message_id", null: false
    t.string "event_key", limit: 96, null: false
    t.string "kind", limit: 32, default: "new_message", null: false
    t.datetime "read_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id"], name: "index_notifications_on_message_id"
    t.index ["room_id"], name: "index_notifications_on_room_id"
    t.index ["user_id", "event_key"], name: "index_notifications_user_event_key", unique: true
    t.index ["user_id", "read_at", "created_at"], name: "index_notifications_user_unread_recent"
    t.index ["user_id", "room_id", "message_id"], name: "index_notifications_user_room_message"
    t.index ["user_id"], name: "index_notifications_on_user_id"
    t.check_constraint "kind::text = 'new_message'::text", name: "notifications_supported_kind"
  end

  create_table "participants", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "group_role", limit: 16
    t.index ["room_id"], name: "index_participants_on_room_id"
    t.index ["user_id", "room_id"], name: "index_participants_on_user_and_room_unique", unique: true
    t.index ["user_id"], name: "index_participants_on_user_id"
    t.check_constraint "group_role IS NULL OR (group_role::text = ANY (ARRAY['owner'::character varying::text, 'member'::character varying::text]))", name: "participants_supported_group_role"
  end

  create_table "private_group_invitations", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.bigint "invited_by_id", null: false
    t.string "status", limit: 16, default: "pending", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["invited_by_id"], name: "index_private_group_invitations_on_invited_by_id"
    t.index ["room_id", "user_id"], name: "index_group_invitations_room_user", unique: true
    t.index ["room_id"], name: "index_private_group_invitations_on_room_id"
    t.index ["user_id", "status", "created_at"], name: "index_group_invitations_inbox"
    t.index ["user_id"], name: "index_private_group_invitations_on_user_id"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'accepted'::character varying::text, 'declined'::character varying::text, 'revoked'::character varying::text])", name: "group_invitations_supported_status"
  end

  create_table "revoked_login_sessions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "session_digest", limit: 64, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["session_digest"], name: "index_revoked_login_sessions_on_session_digest", unique: true
    t.index ["user_id"], name: "index_revoked_login_sessions_on_user_id"
  end

  create_table "room_ai_instruction_revisions", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "editor_id"
    t.integer "revision_number", null: false
    t.text "content", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["editor_id"], name: "index_room_ai_instruction_revisions_on_editor_id"
    t.index ["room_id", "revision_number"], name: "index_room_ai_instructions_unique_revision", unique: true
    t.index ["room_id"], name: "index_room_ai_instruction_revisions_on_room_id"
  end

  create_table "rooms", force: :cascade do |t|
    t.string "name"
    t.boolean "is_private", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "last_message_at"
    t.string "kind", limit: 32
    t.bigint "owner_id"
    t.index ["kind"], name: "index_rooms_on_kind"
    t.index ["name"], name: "index_rooms_on_name", unique: true
    t.check_constraint "kind IS NULL OR (kind::text = ANY (ARRAY['public_room'::character varying::text, 'direct_message'::character varying::text, 'private_group'::character varying::text]))", name: "rooms_supported_kind"
    t.check_constraint "kind::text IS DISTINCT FROM 'private_group'::text OR is_private = true AND owner_id IS NOT NULL", name: "private_group_requires_owner"
  end

  create_table "users", force: :cascade do |t|
    t.string "email", default: "", null: false
    t.string "avatar"
    t.string "encrypted_password", default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at"
    t.datetime "remember_created_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "status", default: 0
    t.integer "role"
    t.integer "current_room"
    t.boolean "share_presence", default: true, null: false
    t.string "display_name", limit: 48
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "ai_account_writing_preferences", "users"
  add_foreign_key "ai_conversation_goals", "rooms"
  add_foreign_key "ai_conversation_goals", "users"
  add_foreign_key "ai_deliverable_revisions", "ai_deliverables"
  add_foreign_key "ai_deliverable_revisions", "users", column: "author_id"
  add_foreign_key "ai_deliverables", "rooms"
  add_foreign_key "ai_deliverables", "users", column: "owner_id"
  add_foreign_key "ai_dialogue_consent_events", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_consent_events", "users", on_delete: :cascade
  add_foreign_key "ai_dialogue_intake_activation_events", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_owner_receipts", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_owner_receipts", "ai_dialogue_simulation_events", on_delete: :cascade
  add_foreign_key "ai_dialogue_owner_transport_events", "ai_dialogue_owner_receipts", on_delete: :cascade
  add_foreign_key "ai_dialogue_paid_grant_events", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_policy_revisions", "rooms", on_delete: :cascade
  add_foreign_key "ai_dialogue_policy_revisions", "users", on_delete: :cascade
  add_foreign_key "ai_dialogue_simulation_events", "ai_dialogue_simulations", on_delete: :cascade
  add_foreign_key "ai_dialogue_simulations", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_evidence_review_events", "messages"
  add_foreign_key "ai_evidence_review_events", "rooms"
  add_foreign_key "ai_evidence_review_events", "users", column: "reviewer_id"
  add_foreign_key "ai_knowledge_assets", "participants", column: "shared_membership_id", on_delete: :nullify
  add_foreign_key "ai_knowledge_assets", "rooms", on_delete: :cascade
  add_foreign_key "ai_knowledge_assets", "users", column: "owner_id", on_delete: :cascade
  add_foreign_key "ai_personal_enablements", "users", on_delete: :cascade
  add_foreign_key "ai_room_context_consents", "rooms"
  add_foreign_key "ai_room_context_consents", "users"
  add_foreign_key "ai_room_custom_writing_preferences", "rooms", on_delete: :cascade
  add_foreign_key "ai_room_custom_writing_preferences", "users", on_delete: :cascade
  add_foreign_key "ai_room_shared_writing_preferences", "rooms", on_delete: :cascade
  add_foreign_key "ai_room_shared_writing_preferences", "users", column: "editor_id", on_delete: :nullify
  add_foreign_key "ai_room_writing_preferences", "rooms"
  add_foreign_key "ai_room_writing_preferences", "users"
  add_foreign_key "ai_usage_reservations", "rooms"
  add_foreign_key "ai_usage_reservations", "users"
  add_foreign_key "conversation_notification_preferences", "rooms", on_delete: :cascade
  add_foreign_key "conversation_notification_preferences", "users", on_delete: :cascade
  add_foreign_key "conversation_read_states", "rooms", on_delete: :cascade
  add_foreign_key "conversation_read_states", "users", on_delete: :cascade
  add_foreign_key "joinables", "rooms"
  add_foreign_key "joinables", "users"
  add_foreign_key "message_reactions", "messages", on_delete: :cascade
  add_foreign_key "message_reactions", "users", on_delete: :cascade
  add_foreign_key "messages", "messages", column: "reply_to_id", on_delete: :nullify
  add_foreign_key "messages", "rooms"
  add_foreign_key "messages", "users"
  add_foreign_key "notifications", "messages", on_delete: :cascade
  add_foreign_key "notifications", "rooms", on_delete: :cascade
  add_foreign_key "notifications", "users", on_delete: :cascade
  add_foreign_key "participants", "rooms"
  add_foreign_key "participants", "users"
  add_foreign_key "private_group_invitations", "rooms", on_delete: :cascade
  add_foreign_key "private_group_invitations", "users", column: "invited_by_id", on_delete: :cascade
  add_foreign_key "private_group_invitations", "users", on_delete: :cascade
  add_foreign_key "revoked_login_sessions", "users", on_delete: :cascade
  add_foreign_key "room_ai_instruction_revisions", "rooms"
  add_foreign_key "room_ai_instruction_revisions", "users", column: "editor_id"
  add_foreign_key "rooms", "users", column: "owner_id"
end
::text", name: "live_owner_proposal_hmacs"
    t.check_constraint "(status::text = 'pending'::text AND reviewed_at IS NULL) OR (status::text <> 'pending'::text AND reviewed_at IS NOT NULL)", name: "live_owner_proposal_review_time"
    t.check_constraint "knowledge_asset_revision >= 0 AND policy_revision > 0", name: "live_owner_proposal_revisions"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'accepted'::character varying::text, 'rejected'::character varying::text, 'stale'::character varying::text])", name: "live_owner_proposal_status"
    t.foreign_key "ai_dialogue_policy_revisions", on_delete: :cascade
    t.foreign_key "ai_dialogue_simulations", on_delete: :cascade
    t.foreign_key "ai_usage_reservations", on_delete: :restrict
    t.foreign_key "rooms", on_delete: :cascade
    t.foreign_key "users", column: "owner_id", on_delete: :cascade
  end

  create_table "ai_dialogue_owner_receipts", force: :cascade do |t|
    t.bigint "ai_dialogue_policy_revision_id"
    t.bigint "ai_dialogue_simulation_event_id"
    t.datetime "acknowledged_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_policy_revision_id"], name: "idx_dialogue_receipt_policy", unique: true
    t.index ["ai_dialogue_simulation_event_id"], name: "idx_dialogue_receipt_event", unique: true
    t.check_constraint "(ai_dialogue_policy_revision_id IS NULL) <> (ai_dialogue_simulation_event_id IS NULL)", name: "dialogue_receipt_exact_source"
  end

  create_table "ai_dialogue_owner_transport_events", force: :cascade do |t|
    t.bigint "ai_dialogue_owner_receipt_id", null: false
    t.integer "sequence", null: false
    t.string "event", limit: 40, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_owner_receipt_id", "sequence"], name: "idx_owner_transport_sequence", unique: true
    t.check_constraint "event::text = ANY (ARRAY['simulate_dispatch'::character varying::text, 'simulate_pre_dispatch_failure'::character varying::text, 'explicit_retry'::character varying::text, 'simulate_transport_acceptance'::character varying::text, 'simulate_definitive_rejection'::character varying::text, 'simulate_timeout'::character varying::text, 'simulate_disconnect'::character varying::text])", name: "owner_transport_event_allowed"
    t.check_constraint "sequence >= 1 AND sequence <= 5", name: "owner_transport_sequence_bound"
  end

  create_table "ai_dialogue_paid_grant_events", force: :cascade do |t|
    t.bigint "ai_dialogue_policy_revision_id", null: false
    t.bigint "activation_event_id", null: false
    t.bigint "previous_event_id"
    t.string "origin", null: false
    t.boolean "granted", null: false
    t.string "provider_model", null: false
    t.string "purpose", null: false
    t.string "profile_fingerprint", limit: 64, null: false
    t.bigint "max_total_ticks", null: false
    t.bigint "max_request_ticks", null: false
    t.integer "max_turns", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_dialogue_policy_revision_id", "id"], name: "idx_dialogue_paid_grant_history"
    t.index ["ai_dialogue_policy_revision_id"], name: "idx_dialogue_paid_grant_root", unique: true, where: "(previous_event_id IS NULL)"
    t.index ["previous_event_id"], name: "idx_dialogue_paid_grant_successor", unique: true, where: "(previous_event_id IS NOT NULL)"
    t.check_constraint "activation_event_id > 0 AND (previous_event_id IS NULL OR previous_event_id > 0) AND (granted OR previous_event_id IS NOT NULL)", name: "dialogue_paid_grant_identity"
    t.check_constraint "max_request_ticks > 0 AND max_total_ticks >= max_request_ticks AND max_turns > 0 AND profile_fingerprint::text ~ '^[0-9a-f]{64}$'::text", name: "dialogue_paid_grant_bounds"
    t.check_constraint "purpose::text = 'reply_unattended'::text AND provider_model::text = 'grok-4.3'::text AND (origin::text = ANY (ARRAY['test_rehearsal'::character varying::text, 'live_pilot'::character varying::text]))", name: "dialogue_paid_grant_origin"
  end

  create_table "ai_dialogue_policy_revisions", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.integer "revision", null: false
    t.string "mode", limit: 16, null: false
    t.bigint "actor_membership_id"
    t.bigint "peer_membership_id"
    t.bigint "peer_id"
    t.datetime "enabled_at"
    t.bigint "max_spend_ticks"
    t.integer "max_turns"
    t.integer "max_duration_seconds"
    t.integer "goal_revision"
    t.integer "personal_revision"
    t.string "context_fingerprint", limit: 64
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "configuration"
    t.string "publication_origin", limit: 16, default: "unclassified", null: false
    t.index ["room_id", "user_id", "revision"], name: "idx_dialogue_policy_revision", unique: true
    t.index ["room_id"], name: "index_ai_dialogue_policy_revisions_on_room_id"
    t.index ["user_id"], name: "index_ai_dialogue_policy_revisions_on_user_id"
    t.check_constraint "configuration IS NULL OR mode::text <> 'off'::text AND jsonb_typeof(configuration) = 'object'::text", name: "dialogue_policy_configuration_shape"
    t.check_constraint "mode::text = 'off'::text OR actor_membership_id IS NOT NULL AND peer_membership_id IS NOT NULL AND peer_id IS NOT NULL AND peer_id <> user_id AND enabled_at IS NOT NULL AND max_spend_ticks IS NOT NULL AND max_spend_ticks > 0 AND max_turns IS NOT NULL AND max_turns > 0 AND max_duration_seconds IS NOT NULL AND max_duration_seconds > 0 AND goal_revision IS NOT NULL AND goal_revision > 0 AND personal_revision IS NOT NULL AND personal_revision >= 0 AND context_fingerprint IS NOT NULL", name: "dialogue_policy_active_bounds"
    t.check_constraint "publication_origin::text = ANY (ARRAY['unclassified'::character varying::text, 'offline'::character varying::text, 'product_setup'::character varying::text])", name: "dialogue_policy_publication_origin"
    t.check_constraint "revision > 0 AND (mode::text = ANY (ARRAY['off'::character varying::text, 'suggest'::character varying::text, 'auto_limited'::character varying::text, 'autonomous'::character varying::text]))", name: "dialogue_policy_mode_revision"
  end

  create_table "ai_dialogue_provider_profiles", force: :cascade do |t|
    t.string "provider", null: false
    t.string "model", null: false
    t.string "verification_origin", null: false
    t.string "credential_fingerprint", limit: 64, null: false
    t.string "provider_api_key_id", null: false
    t.string "provider_user_id", null: false
    t.string "provider_team_id", null: false
    t.string "zdr_status", null: false
    t.jsonb "api_key_acls", null: false
    t.string "model_catalog_id", null: false
    t.jsonb "model_aliases", null: false
    t.string "model_fingerprint", null: false
    t.jsonb "model_input_modalities", null: false
    t.jsonb "model_output_modalities", null: false
    t.jsonb "model_pricing", null: false
    t.string "model_catalog_fingerprint", limit: 64, null: false
    t.string "profile_fingerprint", limit: 64, null: false
    t.datetime "verified_at", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["credential_fingerprint", "id"], name: "idx_dialogue_provider_profile_credential"
    t.index ["profile_fingerprint"], name: "idx_dialogue_provider_profile_fingerprint", unique: true
    t.index ["provider_team_id", "provider_api_key_id"], name: "idx_dialogue_provider_profile_account"
    t.check_constraint "credential_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND model_catalog_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND profile_fingerprint::text ~ '^[0-9a-f]{64}$'::text", name: "dialogue_provider_profile_fingerprints"
    t.check_constraint "jsonb_typeof(api_key_acls) = 'array'::text AND jsonb_typeof(model_aliases) = 'array'::text AND jsonb_typeof(model_input_modalities) = 'array'::text AND jsonb_typeof(model_output_modalities) = 'array'::text AND jsonb_typeof(model_pricing) = 'object'::text", name: "dialogue_provider_profile_snapshot_shape"
    t.check_constraint "length(provider_api_key_id::text) >= 1 AND length(provider_api_key_id::text) <= 128 AND length(provider_user_id::text) >= 1 AND length(provider_user_id::text) <= 128 AND length(provider_team_id::text) >= 1 AND length(provider_team_id::text) <= 128 AND length(model_catalog_id::text) >= 1 AND length(model_catalog_id::text) <= 128 AND length(model_fingerprint::text) >= 1 AND length(model_fingerprint::text) <= 128", name: "dialogue_provider_profile_identifiers"
    t.check_constraint "provider::text = 'xai'::text AND model::text = 'grok-4.3'::text AND (verification_origin::text = ANY (ARRAY['live_api'::character varying::text, 'test_fixture'::character varying::text]))", name: "dialogue_provider_profile_identity"
    t.check_constraint "verified_at < expires_at", name: "dialogue_provider_profile_expiry"
    t.check_constraint "zdr_status::text = ANY (ARRAY['zdr'::character varying::text, 'no_zdr'::character varying::text])", name: "dialogue_provider_profile_zdr"
  end

  create_table "ai_dialogue_simulation_events", force: :cascade do |t|
    t.bigint "ai_dialogue_simulation_id", null: false
    t.integer "sequence", null: false
    t.string "event", limit: 32, null: false
    t.string "state", limit: 32, null: false
    t.string "reason", limit: 32
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "product_evidence_fingerprint", limit: 64
    t.index ["ai_dialogue_simulation_id", "sequence"], name: "idx_dialogue_simulation_sequence", unique: true
    t.check_constraint "(state::text = ANY (ARRAY['paused'::character varying::text, 'escalated'::character varying::text, 'failed'::character varying::text])) AND reason IS NOT NULL OR (state::text <> ALL (ARRAY['paused'::character varying::text, 'escalated'::character varying::text, 'failed'::character varying::text])) AND reason IS NULL", name: "dialogue_simulation_stop_reason"
    t.check_constraint "product_evidence_fingerprint IS NULL OR product_evidence_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND sequence = 5 AND (event::text = 'plan_suggestion'::text AND state::text = 'awaiting_approval'::text OR event::text = 'escalate'::text AND state::text = 'escalated'::text)", name: "dialogue_product_result_evidence"
    t.check_constraint "sequence >= 1 AND sequence <= 8", name: "dialogue_simulation_sequence"
    t.check_constraint "state::text = ANY (ARRAY['eligible'::character varying::text, 'queue_planned'::character varying::text, 'context_planned'::character varying::text, 'policy_checked'::character varying::text, 'awaiting_approval'::character varying::text, 'generation_planned'::character varying::text, 'validation_pending'::character varying::text, 'validated'::character varying::text, 'simulation_completed'::character varying::text, 'paused'::character varying::text, 'escalated'::character varying::text, 'failed'::character varying::text])", name: "dialogue_simulation_state"
  end

  create_table "ai_dialogue_simulations", force: :cascade do |t|
    t.bigint "ai_dialogue_policy_revision_id", null: false
    t.bigint "source_message_id", null: false
    t.bigint "consent_event_id", null: false
    t.integer "machine_version", null: false
    t.string "script_sha256", limit: 64, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source_version", limit: 27
    t.bigint "activation_event_id"
    t.index ["ai_dialogue_policy_revision_id", "source_message_id"], name: "idx_dialogue_simulation_source", unique: true
    t.check_constraint "activation_event_id IS NULL OR activation_event_id > 0 AND source_version IS NOT NULL", name: "dialogue_simulation_activation_identity"
    t.check_constraint "source_message_id > 0 AND consent_event_id > 0 AND machine_version > 0 AND script_sha256::text ~ '^[0-9a-f]{64}$'::text", name: "dialogue_simulation_identity"
    t.check_constraint "source_version IS NULL OR char_length(source_version::text) = 27", name: "dialogue_simulation_source_version"
  end

  create_table "ai_evidence_review_events", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "message_id", null: false
    t.bigint "reviewer_id", null: false
    t.string "source_version_sha256", limit: 64, null: false
    t.string "stance", limit: 20, null: false
    t.string "request_key", limit: 36, null: false
    t.datetime "created_at", null: false
    t.index ["message_id"], name: "index_ai_evidence_review_events_on_message_id"
    t.index ["reviewer_id", "request_key"], name: "index_ai_evidence_reviews_idempotency", unique: true
    t.index ["reviewer_id"], name: "index_ai_evidence_review_events_on_reviewer_id"
    t.index ["room_id", "message_id", "reviewer_id", "id"], name: "index_ai_evidence_reviews_latest"
    t.index ["room_id"], name: "index_ai_evidence_review_events_on_room_id"
    t.check_constraint "length(source_version_sha256::text) = 64", name: "ai_evidence_reviews_version_length"
    t.check_constraint "stance::text = ANY (ARRAY['acknowledged'::character varying::text, 'disputed'::character varying::text, 'withdrawn'::character varying::text])", name: "ai_evidence_reviews_allowed_stance"
  end

  create_table "ai_knowledge_assets", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "owner_id", null: false
    t.bigint "shared_membership_id"
    t.text "body", null: false
    t.string "body_sha256", limit: 64, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["owner_id"], name: "index_ai_knowledge_assets_on_owner_id"
    t.index ["room_id"], name: "index_ai_knowledge_assets_on_room_id"
    t.index ["shared_membership_id"], name: "index_ai_knowledge_assets_on_shared_membership_id"
    t.check_constraint "char_length(body) >= 1 AND char_length(body) <= 2400 AND octet_length(body) <= 9600", name: "knowledge_assets_body_bounds"
    t.check_constraint "lock_version >= 0", name: "knowledge_assets_nonnegative_lock"
  end

  create_table "ai_personal_enablements", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.boolean "enabled", null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_ai_personal_enablements_on_user_id", unique: true
    t.check_constraint "lock_version >= 0", name: "ai_personal_enablements_nonnegative_lock"
  end

  create_table "ai_room_context_consents", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.datetime "granted_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id", "user_id"], name: "index_ai_room_context_consents_unique_member", unique: true
    t.index ["room_id"], name: "index_ai_room_context_consents_on_room_id"
    t.index ["user_id"], name: "index_ai_room_context_consents_on_user_id"
  end

  create_table "ai_room_custom_writing_preferences", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.string "writing_style", limit: 48, null: false
    t.string "language", limit: 8, null: false
    t.string "tone", limit: 24, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_ai_room_custom_writing_preferences_on_room_id"
    t.index ["user_id", "room_id"], name: "index_ai_room_custom_writing_preferences_member_scope", unique: true
    t.index ["user_id"], name: "index_ai_room_custom_writing_preferences_on_user_id"
    t.check_constraint "lock_version >= 0", name: "custom_writing_preferences_nonnegative_lock"
  end

  create_table "ai_room_shared_writing_preferences", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "editor_id"
    t.string "profile_id", limit: 24
    t.string "writing_style", limit: 48, null: false
    t.string "language", limit: 8, null: false
    t.string "tone", limit: 24, null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["editor_id"], name: "index_ai_room_shared_writing_preferences_on_editor_id"
    t.index ["room_id"], name: "index_ai_room_shared_writing_preferences_on_room_id", unique: true
    t.check_constraint "lock_version >= 0", name: "shared_writing_preferences_nonnegative_lock"
  end

  create_table "ai_room_writing_preferences", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.string "profile_id", limit: 24
    t.string "writing_style", limit: 48, default: "polish_clarity", null: false
    t.string "language", limit: 8, default: "auto", null: false
    t.string "tone", limit: 24, default: "neutral", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_ai_room_writing_preferences_on_room_id"
    t.index ["user_id", "room_id"], name: "index_ai_room_writing_preferences_member_scope", unique: true
    t.index ["user_id"], name: "index_ai_room_writing_preferences_on_user_id"
  end

  create_table "ai_usage_reservations", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.string "request_key_hash", limit: 64, null: false
    t.string "purpose", limit: 36, null: false
    t.string "state", limit: 16, default: "reserved", null: false
    t.bigint "reserved_ticks", null: false
    t.bigint "allocated_ticks", null: false
    t.bigint "actual_ticks"
    t.date "day_utc", null: false
    t.date "month_utc", null: false
    t.datetime "uncertain_at"
    t.datetime "settled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "operation_fingerprint", limit: 64
    t.bigint "dialogue_simulation_id"
    t.string "product_evidence_fingerprint", limit: 64
    t.datetime "product_test_dispatch_intent_at"
    t.bigint "live_paid_grant_event_id"
    t.datetime "live_dispatch_intent_at"
    t.string "live_dispatch_request_hmac", limit: 64
    t.string "live_dispatch_evidence_fingerprint", limit: 64
    t.datetime "live_response_observed_at"
    t.string "live_response_origin", limit: 20
    t.string "live_response_status", limit: 48
    t.string "live_response_receipt_hmac", limit: 64
    t.string "live_provider_response_id_hmac", limit: 64
    t.string "live_structured_response_hmac", limit: 64
    t.bigint "live_response_input_tokens"
    t.bigint "live_response_output_tokens"
    t.bigint "live_response_cost_ticks"
    t.string "live_tls_peer_sha256", limit: 64
    t.string "live_tls_body_hmac", limit: 64
    t.string "live_tls_exchange_hmac", limit: 64
    t.string "live_response_retention", limit: 8
    t.index ["dialogue_simulation_id"], name: "idx_usage_dialogue_simulation", unique: true, where: "(dialogue_simulation_id IS NOT NULL)"
    t.index ["live_paid_grant_event_id"], name: "idx_usage_live_paid_grant", where: "(live_paid_grant_event_id IS NOT NULL)"
    t.index ["live_provider_response_id_hmac"], name: "idx_usage_unique_native_response", unique: true, where: "(((live_response_origin)::text = 'http_observed'::text) AND (live_provider_response_id_hmac IS NOT NULL))"
    t.index ["month_utc"], name: "index_ai_usage_reservations_global_month"
    t.index ["request_key_hash"], name: "index_ai_usage_reservations_unique_request", unique: true
    t.index ["room_id", "month_utc"], name: "index_ai_usage_reservations_room_month"
    t.index ["room_id"], name: "index_ai_usage_reservations_on_room_id"
    t.index ["user_id", "day_utc"], name: "index_ai_usage_reservations_user_day"
    t.index ["user_id", "month_utc"], name: "index_ai_usage_reservations_user_month"
    t.index ["user_id", "operation_fingerprint", "created_at"], name: "index_ai_usage_reservations_operation_cooldown"
    t.index ["user_id"], name: "index_ai_usage_reservations_on_user_id"
    t.check_constraint "dialogue_simulation_id IS NULL OR dialogue_simulation_id > 0 AND purpose::text = 'reply_unattended'::text AND operation_fingerprint IS NOT NULL", name: "usage_dialogue_attribution"
    t.check_constraint "live_dispatch_intent_at IS NULL AND live_dispatch_request_hmac IS NULL AND live_dispatch_evidence_fingerprint IS NULL OR live_dispatch_intent_at IS NOT NULL AND live_dispatch_request_hmac IS NOT NULL AND live_dispatch_evidence_fingerprint IS NOT NULL AND live_paid_grant_event_id IS NOT NULL AND live_dispatch_request_hmac::text ~ '^[0-9a-f]{64}$'::text AND live_dispatch_evidence_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND uncertain_at IS NOT NULL AND live_dispatch_intent_at = uncertain_at AND live_dispatch_intent_at >= created_at AND (state::text = 'uncertain'::text AND actual_ticks IS NULL AND settled_at IS NULL AND allocated_ticks = reserved_ticks OR state::text = 'settled'::text AND live_response_observed_at IS NOT NULL AND live_response_origin::text = 'http_observed'::text AND live_tls_exchange_hmac IS NOT NULL AND live_response_cost_ticks IS NOT NULL AND live_response_cost_ticks > 0 AND actual_ticks IS NOT NULL AND actual_ticks = live_response_cost_ticks AND allocated_ticks = actual_ticks AND settled_at IS NOT NULL AND settled_at >= live_response_observed_at)", name: "usage_live_dispatch_intent"
    t.check_constraint "live_paid_grant_event_id IS NULL OR live_paid_grant_event_id > 0 AND dialogue_simulation_id IS NOT NULL AND product_evidence_fingerprint IS NULL AND product_test_dispatch_intent_at IS NULL", name: "usage_live_paid_grant_binding"
    t.check_constraint "live_response_observed_at IS NULL AND live_response_origin IS NULL AND live_response_status IS NULL AND live_response_receipt_hmac IS NULL AND live_provider_response_id_hmac IS NULL AND live_structured_response_hmac IS NULL AND live_response_input_tokens IS NULL AND live_response_output_tokens IS NULL AND live_response_cost_ticks IS NULL OR live_response_observed_at IS NOT NULL AND live_response_origin IS NOT NULL AND live_response_status IS NOT NULL AND live_response_receipt_hmac IS NOT NULL AND live_response_input_tokens IS NOT NULL AND live_response_output_tokens IS NOT NULL AND live_response_cost_ticks IS NOT NULL AND live_dispatch_intent_at IS NOT NULL AND live_response_observed_at >= live_dispatch_intent_at AND live_response_origin::text ~ '^(fixture_transport|http_observed)$'::text AND live_response_status::text ~ '^(structure_observed|reported_output_exceeds_request|reported_cost_exceeds_reservation|invalid_structured_output)$'::text AND live_response_receipt_hmac::text ~ '^[0-9a-f]{64}$'::text AND (live_provider_response_id_hmac IS NULL OR live_provider_response_id_hmac::text ~ '^[0-9a-f]{64}$'::text) AND (live_structured_response_hmac IS NULL OR live_structured_response_hmac::text ~ '^[0-9a-f]{64}$'::text) AND (live_response_status::text = 'structure_observed'::text AND live_structured_response_hmac IS NOT NULL OR live_response_status::text <> 'structure_observed'::text AND live_structured_response_hmac IS NULL) AND live_response_input_tokens > 0 AND live_response_output_tokens > 0 AND live_response_cost_ticks >= 0", name: "usage_live_response_observation"
    t.check_constraint "live_response_retention IS NULL OR live_tls_exchange_hmac IS NOT NULL AND live_response_origin IS NOT NULL AND live_response_origin::text = 'http_observed'::text AND (live_response_retention::text = ANY (ARRAY['enabled'::character varying, 'disabled'::character varying, 'missing'::character varying, 'invalid'::character varying]::text[]))", name: "usage_live_response_retention"
    t.check_constraint "live_tls_peer_sha256 IS NULL AND live_tls_body_hmac IS NULL AND live_tls_exchange_hmac IS NULL OR live_response_origin IS NOT NULL AND live_response_origin::text = 'http_observed'::text AND live_provider_response_id_hmac IS NOT NULL AND live_tls_peer_sha256 IS NOT NULL AND live_tls_peer_sha256::text ~ '^[0-9a-f]{64}$'::text AND live_tls_body_hmac IS NOT NULL AND live_tls_body_hmac::text ~ '^[0-9a-f]{64}$'::text AND live_tls_exchange_hmac IS NOT NULL AND live_tls_exchange_hmac::text ~ '^[0-9a-f]{64}$'::text", name: "usage_live_tls_evidence"
    t.check_constraint "product_evidence_fingerprint IS NULL OR product_evidence_fingerprint::text ~ '^[0-9a-f]{64}$'::text AND dialogue_simulation_id IS NOT NULL AND dialogue_simulation_id > 0 AND purpose::text = 'reply_unattended'::text AND operation_fingerprint IS NOT NULL", name: "usage_product_evidence_binding"
    t.check_constraint "product_test_dispatch_intent_at IS NULL OR product_evidence_fingerprint IS NOT NULL AND state::text = 'uncertain'::text AND uncertain_at IS NOT NULL AND product_test_dispatch_intent_at = uncertain_at AND actual_ticks IS NULL AND settled_at IS NULL AND allocated_ticks = reserved_ticks AND product_test_dispatch_intent_at >= created_at", name: "usage_product_test_dispatch_intent"
    t.check_constraint "reserved_ticks > 0 AND allocated_ticks >= 0 AND (actual_ticks IS NULL OR actual_ticks >= 0)", name: "ai_usage_reservations_nonnegative_ticks"
  end

  create_table "conversation_notification_preferences", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.boolean "muted", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_conversation_notification_preferences_on_room_id"
    t.index ["user_id", "room_id"], name: "index_conversation_notification_preferences_unique", unique: true
    t.index ["user_id"], name: "index_conversation_notification_preferences_on_user_id"
  end

  create_table "conversation_read_states", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.bigint "last_read_message_id", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_conversation_read_states_on_room_id"
    t.index ["user_id", "room_id"], name: "index_conversation_read_states_on_user_and_room", unique: true
    t.index ["user_id"], name: "index_conversation_read_states_on_user_id"
    t.check_constraint "last_read_message_id >= 0", name: "conversation_read_states_nonnegative_cursor"
  end

  create_table "joinables", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["room_id"], name: "index_joinables_on_room_id"
    t.index ["user_id", "room_id"], name: "index_joinables_on_user_and_room_unique", unique: true
    t.index ["user_id"], name: "index_joinables_on_user_id"
  end

  create_table "message_reactions", force: :cascade do |t|
    t.bigint "message_id", null: false
    t.bigint "user_id", null: false
    t.string "emoji", limit: 16, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id", "user_id", "emoji"], name: "index_message_reactions_on_message_user_emoji", unique: true
    t.index ["message_id"], name: "index_message_reactions_on_message_id"
    t.index ["user_id"], name: "index_message_reactions_on_user_id"
  end

  create_table "messages", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.text "body"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "reply_to_id"
    t.boolean "ai_assisted", default: false, null: false
    t.string "origin", limit: 32
    t.index ["reply_to_id"], name: "index_messages_on_reply_to_id"
    t.index ["room_id", "created_at"], name: "index_messages_on_room_id_and_created_at"
    t.index ["room_id"], name: "index_messages_on_room_id"
    t.index ["user_id"], name: "index_messages_on_user_id"
    t.check_constraint "origin IS NULL OR origin::text = 'manual'::text AND ai_assisted = false OR (origin::text = ANY (ARRAY['ai_edited'::character varying::text, 'ai_generated'::character varying::text, 'ai_assisted_legacy'::character varying::text, 'synthetic'::character varying::text])) AND ai_assisted = true", name: "messages_origin_consistent"
  end

  create_table "notifications", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.bigint "message_id", null: false
    t.string "event_key", limit: 96, null: false
    t.string "kind", limit: 32, default: "new_message", null: false
    t.datetime "read_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id"], name: "index_notifications_on_message_id"
    t.index ["room_id"], name: "index_notifications_on_room_id"
    t.index ["user_id", "event_key"], name: "index_notifications_user_event_key", unique: true
    t.index ["user_id", "read_at", "created_at"], name: "index_notifications_user_unread_recent"
    t.index ["user_id", "room_id", "message_id"], name: "index_notifications_user_room_message"
    t.index ["user_id"], name: "index_notifications_on_user_id"
    t.check_constraint "kind::text = 'new_message'::text", name: "notifications_supported_kind"
  end

  create_table "participants", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "room_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "group_role", limit: 16
    t.index ["room_id"], name: "index_participants_on_room_id"
    t.index ["user_id", "room_id"], name: "index_participants_on_user_and_room_unique", unique: true
    t.index ["user_id"], name: "index_participants_on_user_id"
    t.check_constraint "group_role IS NULL OR (group_role::text = ANY (ARRAY['owner'::character varying::text, 'member'::character varying::text]))", name: "participants_supported_group_role"
  end

  create_table "private_group_invitations", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "user_id", null: false
    t.bigint "invited_by_id", null: false
    t.string "status", limit: 16, default: "pending", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["invited_by_id"], name: "index_private_group_invitations_on_invited_by_id"
    t.index ["room_id", "user_id"], name: "index_group_invitations_room_user", unique: true
    t.index ["room_id"], name: "index_private_group_invitations_on_room_id"
    t.index ["user_id", "status", "created_at"], name: "index_group_invitations_inbox"
    t.index ["user_id"], name: "index_private_group_invitations_on_user_id"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'accepted'::character varying::text, 'declined'::character varying::text, 'revoked'::character varying::text])", name: "group_invitations_supported_status"
  end

  create_table "revoked_login_sessions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "session_digest", limit: 64, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["session_digest"], name: "index_revoked_login_sessions_on_session_digest", unique: true
    t.index ["user_id"], name: "index_revoked_login_sessions_on_user_id"
  end

  create_table "room_ai_instruction_revisions", force: :cascade do |t|
    t.bigint "room_id", null: false
    t.bigint "editor_id"
    t.integer "revision_number", null: false
    t.text "content", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["editor_id"], name: "index_room_ai_instruction_revisions_on_editor_id"
    t.index ["room_id", "revision_number"], name: "index_room_ai_instructions_unique_revision", unique: true
    t.index ["room_id"], name: "index_room_ai_instruction_revisions_on_room_id"
  end

  create_table "rooms", force: :cascade do |t|
    t.string "name"
    t.boolean "is_private", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "last_message_at"
    t.string "kind", limit: 32
    t.bigint "owner_id"
    t.index ["kind"], name: "index_rooms_on_kind"
    t.index ["name"], name: "index_rooms_on_name", unique: true
    t.check_constraint "kind IS NULL OR (kind::text = ANY (ARRAY['public_room'::character varying::text, 'direct_message'::character varying::text, 'private_group'::character varying::text]))", name: "rooms_supported_kind"
    t.check_constraint "kind::text IS DISTINCT FROM 'private_group'::text OR is_private = true AND owner_id IS NOT NULL", name: "private_group_requires_owner"
  end

  create_table "users", force: :cascade do |t|
    t.string "email", default: "", null: false
    t.string "avatar"
    t.string "encrypted_password", default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at"
    t.datetime "remember_created_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "status", default: 0
    t.integer "role"
    t.integer "current_room"
    t.boolean "share_presence", default: true, null: false
    t.string "display_name", limit: 48
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "ai_account_writing_preferences", "users"
  add_foreign_key "ai_conversation_goals", "rooms"
  add_foreign_key "ai_conversation_goals", "users"
  add_foreign_key "ai_deliverable_revisions", "ai_deliverables"
  add_foreign_key "ai_deliverable_revisions", "users", column: "author_id"
  add_foreign_key "ai_deliverables", "rooms"
  add_foreign_key "ai_deliverables", "users", column: "owner_id"
  add_foreign_key "ai_dialogue_consent_events", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_consent_events", "users", on_delete: :cascade
  add_foreign_key "ai_dialogue_intake_activation_events", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_owner_receipts", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_owner_receipts", "ai_dialogue_simulation_events", on_delete: :cascade
  add_foreign_key "ai_dialogue_owner_transport_events", "ai_dialogue_owner_receipts", on_delete: :cascade
  add_foreign_key "ai_dialogue_paid_grant_events", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_dialogue_policy_revisions", "rooms", on_delete: :cascade
  add_foreign_key "ai_dialogue_policy_revisions", "users", on_delete: :cascade
  add_foreign_key "ai_dialogue_simulation_events", "ai_dialogue_simulations", on_delete: :cascade
  add_foreign_key "ai_dialogue_simulations", "ai_dialogue_policy_revisions", on_delete: :cascade
  add_foreign_key "ai_evidence_review_events", "messages"
  add_foreign_key "ai_evidence_review_events", "rooms"
  add_foreign_key "ai_evidence_review_events", "users", column: "reviewer_id"
  add_foreign_key "ai_knowledge_assets", "participants", column: "shared_membership_id", on_delete: :nullify
  add_foreign_key "ai_knowledge_assets", "rooms", on_delete: :cascade
  add_foreign_key "ai_knowledge_assets", "users", column: "owner_id", on_delete: :cascade
  add_foreign_key "ai_personal_enablements", "users", on_delete: :cascade
  add_foreign_key "ai_room_context_consents", "rooms"
  add_foreign_key "ai_room_context_consents", "users"
  add_foreign_key "ai_room_custom_writing_preferences", "rooms", on_delete: :cascade
  add_foreign_key "ai_room_custom_writing_preferences", "users", on_delete: :cascade
  add_foreign_key "ai_room_shared_writing_preferences", "rooms", on_delete: :cascade
  add_foreign_key "ai_room_shared_writing_preferences", "users", column: "editor_id", on_delete: :nullify
  add_foreign_key "ai_room_writing_preferences", "rooms"
  add_foreign_key "ai_room_writing_preferences", "users"
  add_foreign_key "ai_usage_reservations", "rooms"
  add_foreign_key "ai_usage_reservations", "users"
  add_foreign_key "conversation_notification_preferences", "rooms", on_delete: :cascade
  add_foreign_key "conversation_notification_preferences", "users", on_delete: :cascade
  add_foreign_key "conversation_read_states", "rooms", on_delete: :cascade
  add_foreign_key "conversation_read_states", "users", on_delete: :cascade
  add_foreign_key "joinables", "rooms"
  add_foreign_key "joinables", "users"
  add_foreign_key "message_reactions", "messages", on_delete: :cascade
  add_foreign_key "message_reactions", "users", on_delete: :cascade
  add_foreign_key "messages", "messages", column: "reply_to_id", on_delete: :nullify
  add_foreign_key "messages", "rooms"
  add_foreign_key "messages", "users"
  add_foreign_key "notifications", "messages", on_delete: :cascade
  add_foreign_key "notifications", "rooms", on_delete: :cascade
  add_foreign_key "notifications", "users", on_delete: :cascade
  add_foreign_key "participants", "rooms"
  add_foreign_key "participants", "users"
  add_foreign_key "private_group_invitations", "rooms", on_delete: :cascade
  add_foreign_key "private_group_invitations", "users", column: "invited_by_id", on_delete: :cascade
  add_foreign_key "private_group_invitations", "users", on_delete: :cascade
  add_foreign_key "revoked_login_sessions", "users", on_delete: :cascade
  add_foreign_key "room_ai_instruction_revisions", "rooms"
  add_foreign_key "room_ai_instruction_revisions", "users", column: "editor_id"
  add_foreign_key "rooms", "users", column: "owner_id"
end
