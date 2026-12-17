# frozen_string_literal: true

# Historical simulations have no reviewed source-version proof. Do not
# backfill the current timestamp and accidentally reauthorize them.
class AddSourceVersionToAiDialogueSimulations < ActiveRecord::Migration[8.1]
  def change
    add_column :ai_dialogue_simulations, :source_version, :string, limit: 27
    add_check_constraint :ai_dialogue_simulations,
      "source_version IS NULL OR char_length(source_version) = 27",
      name: "dialogue_simulation_source_version"
  end
end
