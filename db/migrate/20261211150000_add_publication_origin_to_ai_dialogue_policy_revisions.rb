# frozen_string_literal: true

# Legacy rows remain unclassified; never infer a product setup or grant
# from historical policy/consent. Only a fresh explicit publication can
# establish product_setup provenance.
class AddPublicationOriginToAiDialoguePolicyRevisions < ActiveRecord::Migration[8.1]
  def change
    add_column :ai_dialogue_policy_revisions, :publication_origin, :string,
      limit: 16, null: false, default: "unclassified"
    add_check_constraint :ai_dialogue_policy_revisions,
      "publication_origin IN ('unclassified', 'offline', 'product_setup')",
      name: "dialogue_policy_publication_origin"
  end
end
