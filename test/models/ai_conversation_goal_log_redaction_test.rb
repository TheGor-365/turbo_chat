require "test_helper"

class AiConversationGoalLogRedactionTest < ActiveSupport::TestCase
  test "personal goal and nested text never appear in Rails filtered parameters" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    params = {
      "room_id" => "42",
      "goal" => {
        "purpose" => "Investigate Rails order validation",
        "constraints" => "Do not approve pricing or Friday delivery",
        "desired_outcome" => "Request sanitized reproduction steps",
        "base_revision" => 5
      }
    }
    result = filter.filter(params)
    assert_equal "[FILTERED]", result.fetch("goal")
    assert_equal "42", result.fetch("room_id")
    %w[purpose constraints desired_outcome].each do |field|
      assert_not_includes result.inspect, params.fetch("goal").fetch(field)
    end
    assert_equal "[FILTERED]", filter.filter(goal: params.fetch("goal")).fetch(:goal)
  end

  test "private AI consent choices are redacted without hiding unrelated route metadata" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    %w[0 1].each do |enabled|
      result = filter.filter("room_id" => "42", "consent" => { "enabled" => enabled })
      assert_equal "[FILTERED]", result.fetch("consent")
      assert_equal "42", result.fetch("room_id")
      assert_equal "[FILTERED]", filter.filter(consent: { enabled: enabled }).fetch(:consent)
    end
  end
end
