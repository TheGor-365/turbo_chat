# frozen_string_literal: true

# Metadata only; keep the full original uncertain allocation. No backfill,
# trusted billing receipt, customer/provider text, release or Send.
class RecordLivePilotResponseObservation < ActiveRecord::Migration[8.1]
  TABLE = :ai_usage_reservations
  CONSTRAINT = "usage_live_response_observation"

  def up
    add_column TABLE, :live_response_observed_at, :datetime
    add_column TABLE, :live_response_origin, :string, limit: 20
    add_column TABLE, :live_response_status, :string, limit: 48
    add_column TABLE, :live_response_receipt_hmac, :string, limit: 64
    add_column TABLE, :live_provider_response_id_hmac, :string, limit: 64
    add_column TABLE, :live_structured_response_hmac, :string, limit: 64
    add_column TABLE, :live_response_input_tokens, :bigint
    add_column TABLE, :live_response_output_tokens, :bigint
    add_column TABLE, :live_response_cost_ticks, :bigint
    add_check_constraint TABLE,
      "(live_response_observed_at IS NULL AND live_response_origin IS NULL AND live_response_status IS NULL AND live_response_receipt_hmac IS NULL AND live_provider_response_id_hmac IS NULL AND live_structured_response_hmac IS NULL AND live_response_input_tokens IS NULL AND live_response_output_tokens IS NULL AND live_response_cost_ticks IS NULL) OR (live_response_observed_at IS NOT NULL AND live_response_origin IS NOT NULL AND live_response_status IS NOT NULL AND live_response_receipt_hmac IS NOT NULL AND live_response_input_tokens IS NOT NULL AND live_response_output_tokens IS NOT NULL AND live_response_cost_ticks IS NOT NULL AND live_dispatch_intent_at IS NOT NULL AND live_response_observed_at >= live_dispatch_intent_at AND live_response_origin ~ '^(fixture_transport|http_observed)$' AND live_response_status ~ '^(structure_observed|reported_output_exceeds_request|reported_cost_exceeds_reservation|invalid_structured_output)$' AND live_response_receipt_hmac ~ '^[0-9a-f]{64}$' AND (live_provider_response_id_hmac IS NULL OR live_provider_response_id_hmac ~ '^[0-9a-f]{64}$') AND (live_structured_response_hmac IS NULL OR live_structured_response_hmac ~ '^[0-9a-f]{64}$') AND ((live_response_status = 'structure_observed' AND live_structured_response_hmac IS NOT NULL) OR (live_response_status <> 'structure_observed' AND live_structured_response_hmac IS NULL)) AND live_response_input_tokens > 0 AND live_response_output_tokens > 0 AND live_response_cost_ticks >= 0)",
      name: CONSTRAINT
  end

  def down
    if select_value("SELECT 1 FROM ai_usage_reservations WHERE live_response_observed_at IS NOT NULL LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Preserve response observation and uncertain accounting; use a forward fix."
    end
    remove_check_constraint TABLE, name: CONSTRAINT
    remove_column TABLE, :live_response_cost_ticks
    remove_column TABLE, :live_response_output_tokens
    remove_column TABLE, :live_response_input_tokens
    remove_column TABLE, :live_structured_response_hmac
    remove_column TABLE, :live_provider_response_id_hmac
    remove_column TABLE, :live_response_receipt_hmac
    remove_column TABLE, :live_response_status
    remove_column TABLE, :live_response_origin
    remove_column TABLE, :live_response_observed_at
  end
end
