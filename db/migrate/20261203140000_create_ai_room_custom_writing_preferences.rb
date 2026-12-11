# frozen_string_literal: true

# Independent personal snapshot; no backfill of unknown browser-local history.
class CreateAiRoomCustomWritingPreferences < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_room_custom_writing_preferences do |t|
      t.references :room, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :writing_style, limit: 48, null: false
      t.string :language, limit: 8, null: false
      t.string :tone, limit: 24, null: false
      t.integer :lock_version, null: false, default: 0
      t.timestamps
      t.check_constraint "lock_version >= 0", name: "custom_writing_preferences_nonnegative_lock"
    end
    add_index :ai_room_custom_writing_preferences, [:user_id, :room_id],
      unique: true, name: "index_ai_room_custom_writing_preferences_member_scope"
  end
end
