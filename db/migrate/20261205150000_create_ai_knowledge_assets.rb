# frozen_string_literal: true

# Standalone, explicitly shared room text. No historical backfill or attachment
# import. Deletion of a membership removes the share, not the owner's text.
class CreateAiKnowledgeAssets < ActiveRecord::Migration[8.1]
  def change
    create_table :ai_knowledge_assets do |t|
      t.references :room, null: false, foreign_key: { on_delete: :cascade }
      t.references :owner, null: false, foreign_key: { to_table: :users, on_delete: :cascade }
      t.references :shared_membership, foreign_key: { to_table: :participants, on_delete: :nullify }
      t.text :body, null: false
      t.string :body_sha256, limit: 64, null: false
      t.integer :lock_version, default: 0, null: false
      t.timestamps
      t.check_constraint "lock_version >= 0", name: "knowledge_assets_nonnegative_lock"
      t.check_constraint "char_length(body) BETWEEN 1 AND 2400 AND octet_length(body) <= 9600",
        name: "knowledge_assets_body_bounds"
    end
  end
end
