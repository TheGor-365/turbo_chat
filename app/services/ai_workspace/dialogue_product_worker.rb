# frozen_string_literal: true

module AiWorkspace
  # Explicit bounded preview invocation, NOT an enabled daemon or claim.
  # Reuse the journal's transaction, selection and state machine. No
  # offline environment scope, client source IDs, provider or Send.
  class DialogueProductWorker
    MAX_STEPS = DialogueOfflineWorker::MAX_STEPS

    def run_batch!(actor:, room:, limit: MAX_STEPS)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?
      unless limit.instance_of?(Integer) && limit.between?(1, MAX_STEPS)
        raise Errors::InvalidSelection, "Invalid product worker batch."
      end
      results = []
      limit.times do
        result = DialogueSimulationJournal.new.tick_product_planning!(actor: actor, room: room)
        break unless result
        results << result
      end
      results.freeze
    end

    # Do not change the planning-only batch contract. The later suggestion
    # lifecycle can invoke this bounded maintenance before observing evidence.
    def retire_stale_checked_batch!(actor:, room:, limit: MAX_STEPS)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?
      unless limit.instance_of?(Integer) && limit.between?(1, MAX_STEPS)
        raise Errors::InvalidSelection, "Invalid product worker batch."
      end
      results = []
      limit.times do
        result = DialogueSimulationJournal.new.retire_next_stale_product_candidate!(actor: actor, room: room)
        break unless result
        results << result
      end
      results.freeze
    end
  end
end
