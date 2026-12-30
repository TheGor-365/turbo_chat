# frozen_string_literal: true

# P1-D1: additive entitlement, no payment backfill or authority for old grants.
class CreateAiDialoguePaidPeriods < ActiveRecord::Migration[8.1]
  def up
    create_table :ai_dialogue_paid_periods do |t|
      t.bigint :owner_id, null: false
      t.bigint :room_id, null: false
      t.bigint :customer_id, null: false
      t.string :payment_reference_sha256, limit: 64, null: false
      t.string :evidence_sha256, limit: 64, null: false
      t.bigint :amount_minor, null: false
      t.string :currency, limit: 3, null: false
      t.datetime :paid_at, null: false
      t.datetime :starts_at, null: false
      t.datetime :expires_at, null: false
      t.datetime :cancelled_at
      t.bigint :max_total_ticks, null: false
      t.integer :max_turns, null: false
      t.timestamps
      t.index :owner_id, unique: true, name: "idx_paid_period_owner_once"
      t.index :payment_reference_sha256, unique: true, name: "idx_paid_period_reference_once"
      t.index :evidence_sha256, unique: true, name: "idx_paid_period_evidence_once"
    end
    add_check_constraint :ai_dialogue_paid_periods,
      "owner_id > 0 AND room_id > 0 AND customer_id > 0 AND owner_id <> customer_id AND amount_minor > 0 AND currency ~ '^[A-Z]{3}$' AND payment_reference_sha256 ~ '^[0-9a-f]{64}$' AND evidence_sha256 ~ '^[0-9a-f]{64}$'",
      name: "paid_period_evidence"
    add_check_constraint :ai_dialogue_paid_periods,
      "paid_at <= starts_at AND starts_at < expires_at AND expires_at <= starts_at + interval '31 days' AND (cancelled_at IS NULL OR cancelled_at >= starts_at)",
      name: "paid_period_time"
    add_check_constraint :ai_dialogue_paid_periods,
      "max_total_ticks BETWEEN 1000000000 AND 10000000000 AND max_turns > 0 AND max_turns <= max_total_ticks / 1000000000",
      name: "paid_period_bounds"
    add_reference :ai_dialogue_paid_grant_events, :paid_period, foreign_key: {to_table: :ai_dialogue_paid_periods},
      index: {name: "idx_live_grant_paid_period"}
    add_reference :ai_usage_reservations, :paid_period, foreign_key: {to_table: :ai_dialogue_paid_periods},
      index: {name: "idx_usage_paid_period"}
    add_check_constraint :ai_dialogue_paid_grant_events,
      "paid_period_id IS NULL OR origin = 'live_pilot'", name: "live_grant_paid_period"
    add_check_constraint :ai_usage_reservations,
      "paid_period_id IS NULL OR (live_paid_grant_event_id IS NOT NULL AND purpose = 'reply_unattended')",
      name: "usage_paid_period"
  end

  def down
    if select_value("SELECT 1 FROM ai_dialogue_paid_periods LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Preserve verified payment and period accounting; use a forward fix."
    end
    remove_check_constraint :ai_usage_reservations, name: "usage_paid_period"
    remove_check_constraint :ai_dialogue_paid_grant_events, name: "live_grant_paid_period"
    remove_reference :ai_usage_reservations, :paid_period, foreign_key: {to_table: :ai_dialogue_paid_periods},
      index: {name: "idx_usage_paid_period"}
    remove_reference :ai_dialogue_paid_grant_events, :paid_period, foreign_key: {to_table: :ai_dialogue_paid_periods},
      index: {name: "idx_live_grant_paid_period"}
    drop_table :ai_dialogue_paid_periods
  end
end
