# frozen_string_literal: true

require "test_helper"

class CreateAiDialogueLiveOperatorHandoffsMigrationTest < ActiveSupport::TestCase
  test "rollback refuses to destroy durable handoffs" do
    migration = CreateAiDialogueLiveOperatorHandoffs.new
    dropped = false
    migration.stub(:table_exists?, true) do
      migration.stub(:select_value, true) do
        migration.stub(:drop_table, ->(*) { dropped = true }) do
          assert_raises(ActiveRecord::IrreversibleMigration) { migration.down }
        end
      end
    end
    assert_not dropped
  end

  test "empty handoff table can be rolled back in the migration rehearsal" do
    migration = CreateAiDialogueLiveOperatorHandoffs.new
    dropped = false
    migration.stub(:table_exists?, true) do
      migration.stub(:select_value, false) do
        migration.stub(:drop_table, ->(*) { dropped = true }) { migration.down }
      end
    end
    assert dropped
  end
end
