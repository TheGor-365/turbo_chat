# frozen_string_literal: true

module AiWorkspace
  # Local operator preflight: one aggregate SQL statement, no reservation,
  # settlement, source text, user IDs or provider traffic. This is a snapshot,
  # not evidence that all other writers are stopped or an authorization gate.
  class UsageReadinessReport
    def self.call(path: Rails.root.join("storage", "ai_h3_local_budget.json"))
      raise Errors::Unauthorized unless Rails.env.development? || Rails.env.test?

      legacy = LegacyBudgetCutover.readiness(path: path)
      groups = AiUsageReservation.group(:state).pluck(:state, Arel.sql("COUNT(*)"),
        Arel.sql("SUM(allocated_ticks)"), Arel.sql("SUM(actual_ticks)"))
      states = AiUsageReservation::STATES.to_h do |state|
        [state, {count: 0, allocated_ticks: 0, actual_ticks: 0}]
      end
      unknown = 0
      groups.each do |state, count, allocated, actual|
        if states.key?(state)
          states[state] = {count: count.to_i, allocated_ticks: allocated.to_i,
            actual_ticks: (state == "settled" ? actual.to_i : nil)}
        else
          unknown += count.to_i
        end
      end
      %w[reserved uncertain].each { |state| states[state][:actual_ticks] = nil }
      {
        version: 1, legacy: legacy, postgres: {
          states: states, unknown_state_count: unknown,
          outstanding_allocated_ticks: %w[reserved uncertain].sum { |state| states[state][:allocated_ticks] },
          settled_actual_ticks: states["settled"][:actual_ticks]
        }, legacy_gate_clear_at_inspection: legacy.fetch(:gate_clear),
        reconciliation_performed: false, paid_authorization: false
      }
    end
  end
end
