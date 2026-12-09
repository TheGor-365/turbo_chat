# frozen_string_literal: true

module AiWorkspace
  # Explicit local configuration attached to ONE immutable policy revision.
  # No script execution, context dispatch, budget or Send authority.
  class DialogueConfiguration
    CHANNEL = "chat"
    REQUIRED_ESCALATIONS = %w[unapproved_commitment payment_or_refund missing_required_fact
      human_takeover permission_changed limit_exhausted].freeze
    KEYS = %w[channel timezone windows instruction_revision instruction_sha256 knowledge_receipt escalations].sort.freeze
    SHA = /\A[0-9a-f]{64}\z/

    attr_reader :schedule, :instruction_revision, :instruction_sha256, :knowledge_receipt

    def initialize(schedule:, channel:, instruction_revision: nil, instruction_sha256: nil,
        knowledge_receipt: nil)
      unless schedule.instance_of?(DialogueSchedule) && channel == CHANNEL &&
          ((instruction_revision.nil? && instruction_sha256.nil?) ||
           (instruction_revision.instance_of?(Integer) && instruction_revision.positive? &&
            instruction_sha256.is_a?(String) && SHA.match?(instruction_sha256)))
        raise Errors::InvalidSelection, "Invalid dialogue configuration."
      end
      @schedule = schedule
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
          data.keys.sort == KEYS && data["escalations"] == REQUIRED_ESCALATIONS
        raise Errors::InvalidSelection, "Invalid stored dialogue configuration."
      end
      new(schedule: DialogueSchedule.new(timezone: data["timezone"], windows: data["windows"]),
        channel: data["channel"], instruction_revision: data["instruction_revision"],
        instruction_sha256: data["instruction_sha256"], knowledge_receipt: data["knowledge_receipt"])
    end

    def to_storage
      {"channel" => CHANNEL, "timezone" => schedule.timezone, "windows" => schedule.windows,
        "instruction_revision" => instruction_revision, "instruction_sha256" => instruction_sha256,
        "knowledge_receipt" => knowledge_receipt, "escalations" => REQUIRED_ESCALATIONS}
    end
  end
end
