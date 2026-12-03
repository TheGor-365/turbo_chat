require "test_helper"
require "minitest/mock"

class AiWorkspaceProductionPilotTest < ActiveSupport::TestCase
  def with_pilot_config(values)
    original = values.keys.to_h { |key| [key, ENV[key]] }
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    original.each { |key, value| ENV[key] = value }
  end

  test "production pilot is disabled by default and rejects malformed allowlists" do
    policy = AiWorkspace::ProductionPilot
    Rails.env.stub(:production?, true) do
      with_pilot_config("XAI_PRODUCTION_ENABLED" => nil, "XAI_PRODUCTION_USER_IDS" => users(:one).id.to_s) do
        assert_not policy.enabled?
        assert_raises(AiWorkspace::Errors::Unauthorized) { policy.authorize!(actor: users(:one)) }
      end
      [nil, "", "*", "0", "1, 2", "1,,2"].each do |invalid|
        with_pilot_config("XAI_PRODUCTION_ENABLED" => "1", "XAI_PRODUCTION_USER_IDS" => invalid) do
          assert_empty policy.user_ids
          assert_not policy.enabled?
        end
      end
    end
  end

  test "production pilot permits only explicitly listed persisted users" do
    policy = AiWorkspace::ProductionPilot
    actor = users(:one)
    Rails.env.stub(:production?, true) do
      with_pilot_config("XAI_PRODUCTION_ENABLED" => "1", "XAI_PRODUCTION_USER_IDS" => actor.id.to_s) do
        assert policy.enabled?
        assert policy.authorize!(actor: actor)
        assert_not policy.allowed?(actor: users(:two))
        assert_not policy.allowed?(actor: nil)
        assert_not policy.allowed?(actor: User.new)
        assert_raises(AiWorkspace::Errors::Unauthorized) { policy.authorize!(actor: users(:two)) }
        AiUsageReservation.stub(:table_exists?, false) do
          assert_not policy.enabled?
          assert_not policy.allowed?(actor: actor)
        end
      end
    end
  end
end
