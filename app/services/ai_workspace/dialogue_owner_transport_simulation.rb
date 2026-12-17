# frozen_string_literal: true

module AiWorkspace
  # DIA4a.3b.2b.1: bounded synthetic transport trace, never a real
  # dispatch or delivery receipt. Transport acceptance is not proof that
  # a recipient saw anything. No automatic retry even on known failure.
  class DialogueOwnerTransportSimulation
    MAX_EVENTS = 5
    MAX_ATTEMPTS = 2
    TERMINAL = %i[simulated_accepted simulated_rejected simulated_uncertain].freeze
    TRANSITIONS = {
      ready: {simulate_dispatch: :simulated_in_flight,
        simulate_pre_dispatch_failure: :simulated_pre_dispatch_failed},
      simulated_in_flight: {simulate_transport_acceptance: :simulated_accepted,
        simulate_definitive_rejection: :simulated_rejected,
        simulate_timeout: :simulated_uncertain,
        simulate_disconnect: :simulated_uncertain},
      simulated_pre_dispatch_failed: {explicit_retry: :ready}
    }.transform_values(&:freeze).freeze

    def self.replay(receipt_id:, events:)
      unless Rails.env.test? && receipt_id.instance_of?(Integer) && receipt_id.positive? &&
          events.instance_of?(Array) && events.length.between?(1, MAX_EVENTS)
        raise Errors::InvalidSelection, "Invalid offline transport simulation."
      end
      state = :ready
      attempts = 1
      trace = []
      events.each do |event|
        unless event.instance_of?(Symbol) && TRANSITIONS.fetch(state, {}).key?(event)
          raise Errors::InvalidSelection, "Invalid offline transport transition."
        end
        if event == :explicit_retry
          raise Errors::InvalidSelection, "Offline attempt limit." if attempts >= MAX_ATTEMPTS
          attempts += 1
        end
        state = TRANSITIONS.fetch(state).fetch(event)
        trace << {attempt: attempts, event: event, state: state}.freeze
      end
      {receipt_id: receipt_id, origin: :offline, simulation_state: state,
        attempt: attempts, trace: trace.freeze,
        automatic_retry: false, explicit_retry_possible: state == :simulated_pre_dispatch_failed && attempts < MAX_ATTEMPTS,
        terminal: TERMINAL.include?(state) || (state == :simulated_pre_dispatch_failed && attempts >= MAX_ATTEMPTS),
        delivery_status: :not_attempted}.freeze
    end
  end
end
