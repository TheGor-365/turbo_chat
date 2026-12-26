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
          result = evaluate_payload!(payload, script, fresh)
          observer.revalidate!(actor: actor, room: current, snapshot: fresh)
          result
        end
      end
    end

    # C2-READY-04b.5b.2a: product-only, read-only structured result
    # validation. Explicit armed suggest authority comes from the canonical
    # FIFO observer, not a caller's evidence IDs or model output. No
    # offline scope, claim, journal mutation, provider or Send.
    def validate_next_product!(actor:, room:, evidence:, body:)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?
      unless actor.is_a?(User) && actor.persisted? && room.is_a?(Room) && room.persisted?
        raise Errors::Unauthorized
      end
      invalid! unless evidence.instance_of?(DialogueEvidenceObservation::Snapshot)
      payload = parse!(body)
      observer = DialogueEvidenceObservation.new

      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)
        current.with_lock do
          fresh = observer.revalidate_next_product!(actor: actor, room: current, snapshot: evidence)
          # IDs are safe for lookup only after server FIFO selection and
          # exact evidence revalidation. Keep the same room/dependency
          # locks until the final revalidation and return.
          run = AiDialogueSimulation.joins(:ai_dialogue_policy_revision)
            .where(ai_dialogue_policy_revisions: {room_id: current.id, user_id: actor.id,
              publication_origin: "product_setup", mode: "suggest", revision: fresh.policy_revision})
            .where.not(activation_event_id: nil).find_by(id: fresh.run_id)
          invalid! unless run && run.source_message_id == fresh.source_message_id
          config = run.ai_dialogue_policy_revision.snapshot.configuration
          invalid! unless config&.product_goal_source == DialogueConfiguration::SHARED_GOAL &&
            config.product_preset == DialogueConfiguration::PRODUCT_PRESET &&
            config.script&.sha256 == run.script_sha256
          result = evaluate_payload!(payload, config.script, fresh)
          observer.revalidate_next_product!(actor: actor, room: current, snapshot: fresh)
          result
        end
      end
    end

    # The adapter's normalized text is still untrusted. Match its complete
    # shape against a supplied script and source reference, not authority.
    # No decision, evidence snapshot, fact promotion or journal access.
    # A real result path must reconstruct script/source under current locks.
    def inspect_untrusted!(body:, script:, source_message_id:)
      invalid! unless script.instance_of?(DialogueScript) &&
        source_message_id.instance_of?(Integer) && source_message_id.positive? &&
        body.instance_of?(String) && body.encoding == Encoding::UTF_8
      payload = parse!(body)
      validate_facts!(payload.fetch("facts"), script.definition.fetch("facts"), source_message_id)
      true
    end

    # Decision only, never delivery authority. The dispatcher supplies the
    # reselected operation after committing the observation and settling it.
    # The live wire contains a customer excerpt, not approved FAQ content.
    def review_live!(prepared:, response:, expected_response_hmac:)
      invalid! unless expected_response_hmac.instance_of?(String) &&
        DialoguePaidRequestBinding::SHA.match?(expected_response_hmac) &&
        response.instance_of?(Providers::XaiResponses::Result) && response.frozen? &&
        response.text.instance_of?(String) && response.text.frozen?
      observed = DialoguePaidRequestBinding.observe_live_response!(prepared: prepared, result: response)
      invalid! unless observed[:status] == :structure_observed &&
        observed[:live_response_origin] == "http_observed" && observed[:response_retention] == "enabled" &&
        ActiveSupport::SecurityUtils.secure_compare(observed.fetch(:response_hmac), expected_response_hmac)

      script = prepared.script
      facts = script.definition.fetch("facts")
      # Reconstruct the exact nested source envelope; reject alternate roles,
      # duplicate fields, moved citations and changes to the policy fact set.
      inputs = JSON.parse(prepared.body, max_nesting: 6, object_class: UniqueObject).fetch("input")
      source = JSON.parse(inputs.last.fetch("content"), max_nesting: 3, object_class: UniqueObject)
      invalid! unless inputs.first.fetch("content") == DialogueLiveRequestBinding::SYSTEM &&
        source.is_a?(Hash) && exact_keys?(source, %w[source_ref fact_ids source_text]) &&
        source["source_ref"] == "M#{prepared.source_message_id}" && source["fact_ids"] == facts &&
        source["source_text"].instance_of?(String) && source["source_text"].present? &&
        source["source_text"].length <= ReplyContextBuilder::MAX_MESSAGE_CHARS

      payload = parse!(response.text)
      risk = RISK_PRIORITY.find { |flag| payload["risk_flags"].include?(flag) }
      return result(:handoff, risk.to_sym, facts) if risk
      return result(:handoff, :operator_requested, facts) if payload["proposed_action"] == "handoff"
      if payload["facts"].any? { |fact| fact["state"] != "unknown" }
        return result(:handoff, :unverified_source_claim, facts)
      end
      if payload["proposed_action"] == "reply" && prepared.faq_hmac&.match?(DialoguePaidRequestBinding::SHA)
        return result(:faq_planned, :exact_owner_entry, facts)
      end
      return result(:handoff, :approved_faq_required, facts) unless payload["proposed_action"] == "ask"

      plan = script.evaluate(facts: {})
      return result(:handoff, :missing_required_fact, facts) unless plan.status == :ask
      result(:ask_planned, :missing_required_fact, facts, step_id: plan.step_id, fact_id: plan.fact_id)
    rescue JSON::ParserError, KeyError, TypeError, ArgumentError
      invalid!
    end

    private

    # Shared bounded parser and conservative decision contract; the two
    # public entry points retain independent authorization wrappers.
    def evaluate_payload!(payload, script, evidence)
      facts = script.definition.fetch("facts")
      validate_facts!(payload.fetch("facts"), facts, evidence.source_message_id)
      decide(payload, script, evidence, facts)
    end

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

    def validate_facts!(rows, facts, source_message_id)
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
            row["source_ref"] == "M#{source_message_id}"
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
