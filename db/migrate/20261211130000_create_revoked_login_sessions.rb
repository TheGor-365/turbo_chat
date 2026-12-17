# frozen_string_literal: true

# CookieStore responses that were already in flight may arrive after logout.
# Keep a durable server-side tombstone, not a cache entry or a cookie secret.
class CreateRevokedLoginSessions < ActiveRecord::Migration[8.1]
  def change
    create_table :revoked_login_sessions do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :session_digest, limit: 64, null: false
      t.timestamps
      t.index :session_digest, unique: true
    end
  end
end
