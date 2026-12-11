# frozen_string_literal: true

# Existing offline policy revisions remain historical and cannot be
# automatically upgraded into a scheduled authorization.
class AddConfigurationToAiDialoguePolicyRevisions < ActiveRecord::Migration[8.1]
  def change
    add_column :ai_dialogue_policy_revisions, :configuration, :jsonb
    add_check_constraint :ai_dialogue_policy_revisions,
      "configuration IS NULL OR (mode <> 'off' AND jsonb_typeof(configuration) = 'object')",
      name: "dialogue_policy_configuration_shape"
  end
end
