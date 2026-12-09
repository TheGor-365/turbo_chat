# frozen_string_literal: true

require "digest"
require "json"

module AiWorkspace
  # DIA2b: bounded declarative DAG, not executable user code or a provider
  # prompt. Facts here are explicitly synthetic boolean inputs, not verified
  # evidence. An outcome is a simulation plan, never a Send/tool permit.
  class DialogueScript
    VERSION = 1
    MAX_STEPS = 16
    MAX_FACTS = 16
    MAX_QUESTION_CHARS = 500
    MAX_QUESTION_BYTES = 2_000
    ID = /\A[a-z][a-z0-9_]{0,39}\z/
    Outcome = Struct.new(:status, :step_id, :fact_id, :question, :reason, keyword_init: true)
    attr_reader :definition, :sha256

    def initialize(data)
      invalid! unless exact_keys?(data, %w[version entry facts steps]) &&
        data["version"].eql?(VERSION) && identifier?(data["entry"])
      facts = data["facts"]
      invalid! unless facts.instance_of?(Array) && facts.size.between?(1, MAX_FACTS) &&
        facts.all? { |id| identifier?(id) } && facts.uniq.size == facts.size
      @facts = facts.map { |id| id.dup.freeze }.sort.freeze
      steps = data["steps"]
      invalid! unless steps.instance_of?(Array) && steps.size.between?(1, MAX_STEPS)
      normalized = steps.map { |step| normalize_step(step) }.sort_by { |step| step.fetch("id") }
      @steps = normalized.to_h { |step| [step.fetch("id"), step] }.freeze
      invalid! unless @steps.size == normalized.size
      entry = data["entry"].dup.freeze
      validate_graph!(entry)
      @definition = {"version" => VERSION, "entry" => entry,
        "facts" => @facts, "steps" => normalized.freeze}.freeze
      @sha256 = Digest::SHA256.hexdigest(JSON.generate(@definition)).freeze
      freeze
    end

    # Start at the same entry for every simulation; no hidden cursor, no
    # unknown facts treated as false, no inference from message text.
    def evaluate(facts:)
      invalid! unless facts.instance_of?(Hash) && facts.size <= MAX_FACTS &&
        facts.all? { |id, value| @facts.include?(id) && boolean?(value) }
      step_id = definition.fetch("entry")
      MAX_STEPS.times do
        step = @steps.fetch(step_id)
        case step.fetch("kind")
        when "ask"
          fact = step.fetch("fact")
          return outcome(:ask, step_id, fact_id: fact, question: step.fetch("question")) unless facts.key?(fact)
          step_id = step.fetch("next")
        when "branch"
          fact = step.fetch("fact")
          return outcome(:handoff, step_id, reason: :missing_required_fact, fact_id: fact) unless facts.key?(fact)
          step_id = step.fetch(facts.fetch(fact) ? "if_true" : "if_false")
        when "complete"
          required = step.fetch("requires")
          missing = required.keys.find { |id| !facts.key?(id) }
          return outcome(:handoff, step_id, reason: :missing_required_fact, fact_id: missing) if missing
          mismatch = required.keys.find { |id| !required.fetch(id).eql?(facts.fetch(id)) }
          return outcome(:handoff, step_id, reason: :goal_not_met, fact_id: mismatch) if mismatch
          return outcome(:goal_met, step_id)
        when "handoff"
          return outcome(:handoff, step_id, reason: step.fetch("reason").to_sym)
        end
      end
      invalid! # unreachable for a validated acyclic graph
    end

    private

    def normalize_step(step)
      invalid! unless step.instance_of?(Hash) && identifier?(step["id"])
      id = step.fetch("id").dup.freeze
      case step["kind"]
      when "ask"
        invalid! unless exact_keys?(step, %w[id kind fact question next]) &&
          @facts.include?(step["fact"]) && identifier?(step["next"])
        text = Preprocessors::Text.call(step["question"])
        invalid! unless text.warnings.empty? && text.characters <= MAX_QUESTION_CHARS &&
          text.text.bytesize <= MAX_QUESTION_BYTES &&
          !text.text.match?(RoomAiInstructionRevision::INVALID_CONTROLS) &&
          !text.text.match?(RoomAiInstructionRevision::POSSIBLE_SECRET)
        {"id" => id, "kind" => "ask", "fact" => step["fact"].dup.freeze,
          "question" => text.text, "next" => step["next"].dup.freeze}.freeze
      when "branch"
        invalid! unless exact_keys?(step, %w[id kind fact if_true if_false]) &&
          @facts.include?(step["fact"]) && identifier?(step["if_true"]) && identifier?(step["if_false"])
        {"id" => id, "kind" => "branch", "fact" => step["fact"].dup.freeze,
          "if_true" => step["if_true"].dup.freeze, "if_false" => step["if_false"].dup.freeze}.freeze
      when "complete"
        required = step["requires"]
        invalid! unless exact_keys?(step, %w[id kind requires]) && required.instance_of?(Hash) &&
          required.size.between?(1, MAX_FACTS) &&
          required.all? { |fact, value| @facts.include?(fact) && boolean?(value) }
        {"id" => id, "kind" => "complete",
          "requires" => required.sort.to_h { |fact, value| [fact.dup.freeze, value] }.freeze}.freeze
      when "handoff"
        invalid! unless exact_keys?(step, %w[id kind reason]) &&
          DialogueConfiguration::REQUIRED_ESCALATIONS.include?(step["reason"])
        {"id" => id, "kind" => "handoff", "reason" => step["reason"].dup.freeze}.freeze
      else
        invalid!
      end
    end

    def validate_graph!(entry)
      invalid! unless @steps.key?(entry)
      visiting = {}
      visited = {}
      visit = lambda do |id|
        invalid! if visiting[id] || !@steps.key?(id)
        return if visited[id]
        visiting[id] = true
        step = @steps.fetch(id)
        targets = case step.fetch("kind")
        when "ask" then [step.fetch("next")]
        when "branch" then [step.fetch("if_true"), step.fetch("if_false")]
        else []
        end
        targets.each { |target| visit.call(target) }
        visiting.delete(id)
        visited[id] = true
      end
      visit.call(entry)
      invalid! unless visited.size == @steps.size
    end

    def exact_keys?(value, keys)
      value.instance_of?(Hash) && value.keys.all? { |key| key.instance_of?(String) } &&
        value.keys.sort == keys.sort
    end

    def identifier?(value)
      value.instance_of?(String) && value.valid_encoding? && ID.match?(value)
    end

    def boolean?(value)
      value.equal?(true) || value.equal?(false)
    end

    def outcome(status, step_id, **attributes)
      Outcome.new(status: status, step_id: step_id, **attributes).freeze
    end

    def invalid!
      raise Errors::InvalidSelection, "Invalid dialogue script."
    end
  end
end
