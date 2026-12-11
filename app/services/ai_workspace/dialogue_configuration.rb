# frozen_string_literal: true

module AiWorkspace
  # Explicit local configuration attached to ONE immutable policy revision.
  # No script execution, context dispatch, budget or Send authority.
  class DialogueConfiguration
    CHANNEL = "chat"
    REQUIRED_ESCALATIONS = %w[unapproved_commitment payment_or_refund missing_required_fact
      human_takeover permission_changed limit_exhausted].freeze
    KEYS = %w[channel timezone windows instruction_revision instruction_sha256 knowledge_receipt escalations].sort.freeze
    SCRIPT_KEYS = (KEYS + %w[script script_sha256]).sort.freeze
    PRODUCT_KEYS = (SCRIPT_KEYS + %w[product_preset product_locale]).sort.freeze
    SHARED_GOAL_KEYS = (PRODUCT_KEYS + %w[product_goal_source]).sort.freeze
    SHARED_GOAL = "room_instructions".freeze
    PRODUCT_PRESET = "clarify_and_handoff_v1".freeze
    PRODUCT_LOCALES = %w[en ru es hy].freeze
    SHA = /\A[0-9a-f]{64}\z/

    attr_reader :schedule, :instruction_revision, :instruction_sha256, :knowledge_receipt, :script,
      :product_preset, :product_locale, :product_goal_source

    def initialize(schedule:, channel:, instruction_revision: nil, instruction_sha256: nil,
        knowledge_receipt: nil, script: nil, product_preset: nil, product_locale: nil, product_goal_source: nil)
      unless schedule.instance_of?(DialogueSchedule) && channel == CHANNEL &&
          (script.nil? || script.instance_of?(DialogueScript)) &&
          ((instruction_revision.nil? && instruction_sha256.nil?) ||
           (instruction_revision.instance_of?(Integer) && instruction_revision.positive? &&
            instruction_sha256.is_a?(String) && SHA.match?(instruction_sha256)))
        raise Errors::InvalidSelection, "Invalid dialogue configuration."
      end
      unless (product_preset.nil? && product_locale.nil?) ||
          (product_preset == PRODUCT_PRESET && PRODUCT_LOCALES.include?(product_locale) && script)
        raise Errors::InvalidSelection, "Invalid product preset metadata."
      end
      unless product_goal_source.nil? ||
          (product_goal_source == SHARED_GOAL && product_preset == PRODUCT_PRESET && instruction_revision && instruction_sha256)
        raise Errors::InvalidSelection, "Invalid product goal source."
      end
      @product_goal_source = product_goal_source&.dup&.freeze
      @product_preset = product_preset&.dup&.freeze
      @product_locale = product_locale&.dup&.freeze
      @schedule = schedule
      @script = script
      @instruction_revision = instruction_revision
      @instruction_sha256 = instruction_sha256&.dup&.freeze
      if knowledge_receipt
        unless knowledge_receipt.instance_of?(Hash) &&
            knowledge_receipt.keys.all? { |key| key.is_a?(String) } &&
            knowledge_receipt.keys.sort == %w[fingerprint ids] &&
            KnowledgeAssets.valid_ids?(knowledge_receipt["ids"]) &&
            knowledge_receipt["fingerprint"].is_a?(String) && SHA.match?(knowledge_receipt["fingerprint"])
          raise Errors::InvalidSelection, "Invalid dialogue knowledge reference."
        end
        @knowledge_receipt = {
          "ids" => knowledge_receipt.fetch("ids").dup.freeze,
          "fingerprint" => knowledge_receipt.fetch("fingerprint").dup.freeze
        }.freeze
      end
      freeze
    end

    def self.from_storage(data)
      unless data.instance_of?(Hash) && data.keys.all? { |key| key.is_a?(String) } &&
          [KEYS, SCRIPT_KEYS, PRODUCT_KEYS, SHARED_GOAL_KEYS].include?(data.keys.sort) && data["escalations"] == REQUIRED_ESCALATIONS
        raise Errors::InvalidSelection, "Invalid stored dialogue configuration."
      end
      script = nil
      if data.keys.sort == SHARED_GOAL_KEYS && data["product_goal_source"] != SHARED_GOAL
        raise Errors::InvalidSelection, "Invalid stored product goal source."
      end
      if [SCRIPT_KEYS, PRODUCT_KEYS, SHARED_GOAL_KEYS].include?(data.keys.sort)
        script = DialogueScript.new(data.fetch("script"))
        unless data["script_sha256"] == script.sha256
          raise Errors::InvalidSelection, "Stored dialogue script changed."
        end
      end
      new(schedule: DialogueSchedule.new(timezone: data["timezone"], windows: data["windows"]),
        channel: data["channel"], instruction_revision: data["instruction_revision"],
        instruction_sha256: data["instruction_sha256"], knowledge_receipt: data["knowledge_receipt"], script: script,
        product_preset: data["product_preset"], product_locale: data["product_locale"],
        product_goal_source: data["product_goal_source"])
    end

    def to_storage
      data = {"channel" => CHANNEL, "timezone" => schedule.timezone, "windows" => schedule.windows,
        "instruction_revision" => instruction_revision, "instruction_sha256" => instruction_sha256,
        "knowledge_receipt" => knowledge_receipt, "escalations" => REQUIRED_ESCALATIONS}
      data.merge!("script" => script.definition, "script_sha256" => script.sha256) if script
      data.merge!("product_preset" => product_preset, "product_locale" => product_locale) if product_preset
      data["product_goal_source"] = product_goal_source if product_goal_source
      data
    end
  end
end
