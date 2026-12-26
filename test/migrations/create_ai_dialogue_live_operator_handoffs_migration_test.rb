# frozen_string_literal: true

require "test_helper"
require_relative "../../db/migrate/20261226200000_create_ai_dialogue_live_operator_handoffs"

class CreateAiDialogueLiveOperatorHandoffsMigrationTest < ActiveSupport::TestCase
  test "rollback refuses to destroy durable handoffs" do
    migration = CreateAiDialogueLiveOperatorHandoffs.new
    dropped = false
    connection = Object.new
    connection.define_singleton_method(:table_exists?) { |_| true }
    connection.define_singleton_method(:select_value) { |_| 1 }
    connection.define_singleton_method(:drop_table) { |_| dropped = true }
    migration.define_singleton_method(:connection) { connection }
    assert_raises(ActiveRecord::IrreversibleMigration) { migration.down }
    assert_not dropped
  end

  test "empty handoff table can be rolled back in the migration rehearsal" do
    migration = CreateAiDialogueLiveOperatorHandoffs.new
    dropped = false
    connection = Object.new
    connection.define_singleton_method(:table_exists?) { |_| true }
    connection.define_singleton_method(:select_value) { |_| 0 }
    connection.define_singleton_method(:drop_table) { |_| dropped = true }
    migration.define_singleton_method(:connection) { connection }
    migration.down
    assert dropped
  end
end
