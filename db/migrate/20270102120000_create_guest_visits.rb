class CreateGuestVisits < ActiveRecord::Migration[8.1]
  def change
    create_table :guest_visits do |t|
      t.references :operator, null: false, foreign_key: {to_table: :users}
      t.references :visitor, null: false, index: {unique: true}, foreign_key: {to_table: :users}
      t.references :room, null: false, index: {unique: true}, foreign_key: true
      t.string :key_digest, limit: 64, null: false
      t.datetime :expires_at, null: false
      t.datetime :revoked_at
      t.timestamps
    end
    add_index :guest_visits, :key_digest, unique: true
  end
end
