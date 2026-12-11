# frozen_string_literal: true

module AiWorkspace
  # Durable TEST-ONLY transport trace. Reuses the pure simulator rather
  # than inventing a second state machine. No network, outbox or delivery.
  class DialogueOwnerTransportJournal
    class Conflict < StandardError; end

    def read(actor:, room:, event_key:)
      with_receipt(actor, room, event_key) do |receipt|
        snapshot(receipt, events_for(receipt))
      end
    end

    def append!(actor:, room:, event_key:, expected_sequence:, event:, confirmed:)
      unless confirmed == true && expected_sequence.instance_of?(Integer) &&
          expected_sequence.between?(0, DialogueOwnerTransportSimulation::MAX_EVENTS - 1)
        raise Errors::InvalidSelection
      end
      with_receipt(actor, room, event_key) do |receipt|
        # An acknowledgement ends new synthetic transport work. A pre-existing
        # trace is retained and remains readable as history.
        raise Errors::InvalidSelection, "Pending receipt required." if receipt.acknowledged_at
        events = events_for(receipt)
        raise Conflict, "Stale transport sequence." unless events.length == expected_sequence
        result = snapshot(receipt, events + [event])
        AiDialogueOwnerTransportEvent.create!(ai_dialogue_owner_receipt: receipt,
          sequence: expected_sequence + 1, event: event.to_s)
        result
      end
    end

    private

    def with_receipt(actor, room, event_key)
      DialogueOwnerEventHistory.new.with_recorded_event(actor: actor, room: room,
        event_key: event_key) do |_entry, source|
        receipt = AiDialogueOwnerReceipt.lock.find_by(source)
        raise Errors::InvalidSelection, "Receipt not recorded." unless receipt
        yield receipt
      end
    end

    def events_for(receipt)
      rows = AiDialogueOwnerTransportEvent.where(ai_dialogue_owner_receipt: receipt)
        .order(:sequence).limit(DialogueOwnerTransportSimulation::MAX_EVENTS + 1).pluck(:sequence, :event)
      allowed = DialogueOwnerTransportSimulation::TRANSITIONS.values.flat_map(&:keys)
      rows.each_with_index.map do |(sequence, name), index|
        event = allowed.find { |candidate| candidate.to_s == name }
        raise Errors::InvalidSelection, "Invalid recorded transport history." unless event && sequence == index + 1
        event
      end
    end

    def snapshot(receipt, events)
      if events.empty?
        return {receipt_id: receipt.id, origin: :offline, simulation_state: :ready,
          sequence: 0, attempt: 1, trace: [].freeze, automatic_retry: false,
          explicit_retry_possible: false, terminal: false, delivery_status: :not_attempted}.freeze
      end
      DialogueOwnerTransportSimulation.replay(receipt_id: receipt.id, events: events)
        .merge(sequence: events.length).freeze
    end
  end
end
