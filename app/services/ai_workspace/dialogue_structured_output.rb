# frozen_string_literal: true

require "json"

module AiWorkspace
  # DIA3c.3b: strictly bounded synthetic model-output contract.
  # A valid shape/citation proves neither the asserted fact nor risk absence.
  # No automatic fact promotion, prose, tool execution, journal write, or Send.
  class DialogueStructuredOutput
    VERSION = 1
    MAX_BYTES = 4_096
    ACTIONS = %w[ask reply complete handoff].freeze
    STATES = %w[unknown inferred source_reported].freeze
    RISK_PRIORITY = %w[human_takeover payment_or_refund unapproved_commitment
      permission_changed limit_exhausted missing_required_fact].freeze

    class UniqueObject < Hash
      def []=(key, value)
        raise Errors::InvalidSelection, "Duplicate dialogue output field." if key?(key)
        super
      end
    end
    private_constant :UniqueObject

    Result = Struct.new(:status, :reason, :step_id, :fact_id, :unverified_fact_ids, keyword_init: true) do
      def fact_verified?
        false
      end

      def paid_authorized?
        false
      end

      def send_authorized?
        false
      end
    end

    def validate!(actor:, room:, evidence:, body:)
      payload = parse!(body)
      observer = DialogueEvidenceObservation.new
      # The observer is test-only and requires the exact current scope.
      fresh = observer.revalidate!(actor: actor, room: room, snapshot: evidence)
      current = Room.find_by(id: room.id)
      raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)

      ActiveRecord::Base.uncached do
        current.with_lock do
          fresh = observer.revalidate!(actor: actor, room: current, snapshot: fresh)
          scope = DialogueOfflineScope.current
          policy = scope && DialogueOfflineScope.current_policy(scope, actor, current)
          invalid! unless policy && policy.revision == fresh.policy_revision
          script = policy.snapshot.configuration.script
          facts = script.definition.fetch("facts")
          validate_facts!(payload.fetch("facts"), facts, fresh)
          result = decide(payload, script, fresh, facts)
          observer.revalidate!(actor: actor, room: current, snapshot: fresh)
          result
        end
      end
    end

    private

    def parse!(body)
      invalid! unless body.instance_of?(String) && body.valid_encoding? &&
        body.bytesize.between?(1, MAX_BYTES)
      value = JSON.parse(body, max_nesting: 6, allow_nan: false, object_class: UniqueObject)
      invalid! unless exact_keys?(value, %w[version proposed_action risk_flags facts]) &&
        value["version"].eql?(VERSION) && ACTIONS.include?(value["proposed_action"])
      risks = value["risk_flags"]
      invalid! unless risks.instance_of?(Array) && risks.size <= RISK_PRIORITY.size &&
        risks.uniq == risks && risks.all? { |risk| RISK_PRIORITY.include?(risk) }
      value
    rescue JSON::ParserError, EncodingError, ArgumentError, TypeError
      invalid!
    end

    def validate_facts!(rows, facts, evidence)
      invalid! unless rows.instance_of?(Array) && rows.size == facts.size &&
        rows.size.between?(1, DialogueScript::MAX_FACTS)
      rows.each do |row|
        invalid! unless exact_keys?(row, %w[id state value source_ref]) &&
          facts.include?(row["id"]) && STATES.include?(row["state"])
        case row["state"]
        when "unknown"
          invalid! unless row["value"].nil? && row["source_ref"].nil?
        when "inferred"
          invalid! unless boolean?(row["value"]) && row["source_ref"].nil?
        when "source_reported"
          # Citation is only a reference to a source the model may have
          # seen; do not claim the source actually entails this assertion.
          invalid! unless boolean?(row["value"]) &&
            row["source_ref"] == "M#{evidence.source_message_id}"
        end
      end
      invalid! unless rows.map { |row| row.fetch("id") }.sort == facts.sort
    end

    def decide(payload, script, evidence, facts)
      # Model-supplied flags can only make the outcome more restrictive.
      risk = RISK_PRIORITY.find { |flag| payload["risk_flags"].include?(flag) }
      return result(:handoff, risk.to_sym, facts) if risk
      return result(:handoff, :missing_required_fact, facts) if
        %w[disputed withdrawn stale].include?(evidence.personal_stance)

      # No independently verified fact mapping exists yet. In particular,
      # a true model boolean, matching citation, and acknowledged message
      # do not populate this map. The canonical script can only ask or stop.
      plan = script.evaluate(facts: {})
      if payload["proposed_action"] == "ask" && plan.status == :ask
        result(:ask_planned, :missing_required_fact, facts,
          step_id: plan.step_id, fact_id: plan.fact_id)
      else
        result(:handoff, :missing_required_fact, facts)
      end
    end

    def result(status, reason, facts, **details)
      Result.new(status: status, reason: reason,
        unverified_fact_ids: facts.map { |id| id.dup.freeze }.freeze, **details).freeze
    end

    def exact_keys?(value, keys)
      value.is_a?(Hash) && value.keys.sort == keys.sort
    end

    def boolean?(value)
      value.equal?(true) || value.equal?(false)
    end

    def invalid!
      raise Errors::InvalidSelection, "Invalid structured dialogue output."
    end
  end
end
