# frozen_string_literal: true

module AiWorkspace
  # DIA4a.3b.2c: bounded owner notification history / synthetic inbox
  # preparation. No route, worker schedule, live notification or Send.
  # Existing Message#origin values do NOT establish unattended attribution:
  # an ai_generated message can be manually sent. No auto-send projection
  # until an atomic, authorized committed output identity exists.
  class DialogueOwnerNotificationInbox
    MAX_PAGE = 20
    DEFAULT_PAGE = 10

    def read(actor:, room:, after_revision: 0, after_event_id: 0, limit: DEFAULT_PAGE)
      page(actor: actor, room: room, after_revision: after_revision,
        after_event_id: after_event_id, limit: limit, prepare: false)
    end

    def prepare!(actor:, room:, after_revision: 0, after_event_id: 0, limit: DEFAULT_PAGE, confirmed:)
      raise Errors::InvalidSelection unless confirmed == true
      page(actor: actor, room: room, after_revision: after_revision,
        after_event_id: after_event_id, limit: limit, prepare: true)
    end

    private

    def page(actor:, room:, after_revision:, after_event_id:, limit:, prepare:)
      raise Errors::Unauthorized unless Rails.env.test?
      unless limit.instance_of?(Integer) && limit.between?(1, MAX_PAGE)
        raise Errors::InvalidSelection
      end
      # The canonical history takes room + membership locks. Retain them
      # across the bounded receipt/trace reads or writes in one savepoint.
      # The result inside an outer transaction is not a commit receipt.
      Room.transaction(requires_new: true) do
        history = DialogueOwnerEventHistory.new.read(actor: actor, room: room,
          after_revision: after_revision, after_event_id: after_event_id, limit: limit)
        receipts = DialogueOwnerReceiptStore.new
        journal = DialogueOwnerTransportJournal.new
        project = lambda do |entry|
          args = {actor: actor, room: room, event_key: entry.fetch(:event_key)}
          receipt = prepare ? receipts.record!(**args) : receipts.read(**args)
          transport = journal.read(**args) if receipt.fetch(:receipt_id)
          {receipt: receipt, transport: transport,
            delivery_status: :not_attempted}.freeze
        end
        {mode_changes: history.mode_changes.map(&project).freeze,
          simulation_events: history.simulation_events.map(&project).freeze,
          next_revision: history.next_revision, next_event_id: history.next_event_id,
          more_revisions: history.more_revisions, more_events: history.more_events,
          origin: :offline, actual_delivery_authorized: false,
          actual_auto_send_authorized: false,
          auto_send_status: :committed_attribution_required}.freeze
      end
    end
  end
end
