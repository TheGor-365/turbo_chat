# frozen_string_literal: true

module AiWorkspace
  # Test-only durable inbox preparation and explicit synthetic owner ack.
  # Message mute applies to ordinary message alerts, not audit visibility.
  # This is NOT an external notification sender or proof of delivery.
  class DialogueOwnerReceiptStore
    def read(actor:, room:, event_key:)
      with_event(actor, room, event_key) do |entry, source|
        snapshot(entry, AiDialogueOwnerReceipt.find_by(source))
      end
    end

    def record!(actor:, room:, event_key:)
      with_event(actor, room, event_key) do |entry, source|
        row = AiDialogueOwnerReceipt.create_or_find_by!(source)
        snapshot(entry, row)
      end
    end

    def acknowledge!(actor:, room:, event_key:, confirmed:)
      raise Errors::InvalidSelection unless confirmed == true
      with_event(actor, room, event_key) do |entry, source|
        row = AiDialogueOwnerReceipt.lock.find_by(source)
        raise Errors::InvalidSelection, "Receipt not recorded." unless row
        row.update!(acknowledged_at: Time.current) unless row.acknowledged_at
        snapshot(entry, row)
      end
    end

    # Explicit test-only trace against a currently accessible, existing
    # pending receipt. Do not hold a DB lock across a real transport call.
    # The result is ephemeral and cannot advance persisted receipt state.
    def simulate_transport(actor:, room:, event_key:, events:, confirmed:)
      raise Errors::InvalidSelection unless confirmed == true
      with_event(actor, room, event_key) do |entry, source|
        row = AiDialogueOwnerReceipt.lock.find_by(source)
        raise Errors::InvalidSelection, "Pending receipt required." unless row && row.acknowledged_at.nil?
        DialogueOwnerTransportSimulation.replay(receipt_id: row.id, events: events)
          .merge(event_key: entry.fetch(:event_key)).freeze
      end
    end

    private

    def with_event(actor, room, event_key, &block)
      DialogueOwnerEventHistory.new.with_recorded_event(actor: actor, room: room,
        event_key: event_key, &block)
    end

    def snapshot(entry, row)
      {event: entry, receipt_id: row&.id,
        receipt_status: row.nil? ? :not_recorded : (row.acknowledged_at ? :acknowledged : :pending),
        acknowledged_at: row&.acknowledged_at&.to_time&.utc&.freeze,
        delivery_status: :not_attempted}.freeze
    end
  end
end
