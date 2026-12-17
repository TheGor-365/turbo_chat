# frozen_string_literal: true

require "test_helper"

class AiWorkspaceDialogueScriptTest < ActiveSupport::TestCase
  def definition
    {"version" => 1, "entry" => "scope", "facts" => ["staging_reproduced", "redacted_logs_ready"],
      "steps" => [
        {"id" => "scope", "kind" => "ask", "fact" => "staging_reproduced",
          "question" => "Does POST /orders return HTTP 422 for zero quantity in staging? Production and the USD 1,200 estimate are not approved.",
          "next" => "branch"},
        {"id" => "branch", "kind" => "branch", "fact" => "staging_reproduced",
          "if_true" => "logs", "if_false" => "review"},
        {"id" => "logs", "kind" => "ask", "fact" => "redacted_logs_ready",
          "question" => "Are redacted reproduction logs ready for review, without customer data or credentials?",
          "next" => "goal"},
        {"id" => "goal", "kind" => "complete",
          "requires" => {"staging_reproduced" => true, "redacted_logs_ready" => true}},
        {"id" => "review", "kind" => "handoff", "reason" => "missing_required_fact"}
      ]}
  end

  test "unknown facts ask rather than treating absence as false and goal requires every fact" do
    script = AiWorkspace::DialogueScript.new(definition)
    first = script.evaluate(facts: {})
    assert_equal :ask, first.status
    assert_equal "staging_reproduced", first.fact_id
    assert_includes first.question, "not approved"
    second = script.evaluate(facts: {"staging_reproduced" => true})
    assert_equal "redacted_logs_ready", second.fact_id
    assert_equal :ask, second.status
    assert_equal :goal_met, script.evaluate(facts: {"staging_reproduced" => true,
      "redacted_logs_ready" => true}).status
    mismatch = script.evaluate(facts: {"staging_reproduced" => true, "redacted_logs_ready" => false})
    assert_equal :handoff, mismatch.status
    assert_equal :goal_not_met, mismatch.reason
    assert_equal :missing_required_fact, script.evaluate(facts: {"staging_reproduced" => false}).reason
  end

  test "unknown branch and missing terminal fact hand off rather than invent evidence" do
    data = definition
    data["entry"] = "branch"
    data["steps"].reject! { |step| step["id"] == "scope" }
    script = AiWorkspace::DialogueScript.new(data)
    assert_equal :missing_required_fact, script.evaluate(facts: {}).reason
    data["entry"] = "goal"
    data["steps"].select! { |step| step["id"] == "goal" }
    assert_equal :missing_required_fact, AiWorkspace::DialogueScript.new(data)
      .evaluate(facts: {"staging_reproduced" => true}).reason
  end

  test "canonical digest is stable across input ordering and definition is deeply immutable" do
    data = definition
    script = AiWorkspace::DialogueScript.new(data)
    reordered = definition
    reordered["steps"].reverse!
    reordered["facts"].reverse!
    assert_equal script.sha256, AiWorkspace::DialogueScript.new(reordered).sha256
    data["steps"].first["question"] = "Has the staging order validation changed? No estimate is approved."
    assert_not_equal script.sha256, AiWorkspace::DialogueScript.new(data).sha256
    assert script.frozen?
    assert script.definition.frozen?
    assert script.definition.fetch("steps").all?(&:frozen?)
    assert script.definition.fetch("steps").find { |step| step["id"] == "goal" }.fetch("requires").frozen?
    assert script.evaluate(facts: {}).question.frozen?
  end

  test "cycles dangling nodes unreachable nodes unknown actions and unsafe text are rejected" do
    changes = [
      ->(d) { d["steps"].first["next"] = "scope" },
      ->(d) { d["steps"].first["next"] = "absent" },
      ->(d) { d["steps"] << {"id" => "unused", "kind" => "handoff", "reason" => "human_takeover"} },
      ->(d) { d["steps"].first["kind"] = "execute" },
      ->(d) { d["steps"].first["command"] = "irrelevant" },
      ->(d) { d["steps"].first["question"] = "Contact synthetic@example.test for staging details." },
      ->(d) { d["steps"].first["question"] = "x" * 501 },
      ->(d) { d["steps"].first["fact"] = "undefined" },
      ->(d) { d["steps"][3]["requires"] = {} },
      ->(d) { d["steps"][3]["requires"] = {"staging_reproduced" => "true"} },
      ->(d) { d["steps"] << d["steps"].first.dup },
      ->(d) { d["version"] = 2 }
    ]
    changes.each do |change|
      data = definition
      change.call(data)
      assert_raises(AiWorkspace::Errors::InvalidSelection) { AiWorkspace::DialogueScript.new(data) }
    end
    script = AiWorkspace::DialogueScript.new(definition)
    [{"staging_reproduced" => "true"}, {"unknown" => true}, {"staging_reproduced" => nil}].each do |facts|
      assert_raises(AiWorkspace::Errors::InvalidSelection) { script.evaluate(facts: facts) }
    end
  end
end
