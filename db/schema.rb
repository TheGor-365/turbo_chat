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
