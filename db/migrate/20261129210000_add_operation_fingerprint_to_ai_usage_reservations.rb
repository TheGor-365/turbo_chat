class AddOperationFingerprintToAiUsageReservations < ActiveRecord::Migration[8.1]
  def change
    add_column :ai_usage_reservations, :operation_fingerprint, :string, limit: 64
    add_index :ai_usage_reservations, [:user_id, :operation_fingerprint, :created_at],
      name: "index_ai_usage_reservations_operation_cooldown"
  end
end
