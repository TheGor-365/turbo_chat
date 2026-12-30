# frozen_string_literal: true

module AiWorkspace
  # Privileged internal operations ONLY. No controller, public callback,
  # checkout, stored financial document or automatic payment verification.
  # An operator must first independently reconcile a lawful invoice/bank
  # payment against authoritative evidence and approved commercial terms.
  # This records that attestation, not a provider receipt or payout proof.
  class DialoguePaidPeriod
    Conflict = DialoguePolicyStore::Conflict
    CONFIRMATION = "verified_lawful_invoice_payment"

    def activate!(actor:, room:, payment_reference_sha256:, evidence_sha256:,
        amount_minor:, currency:, paid_at:, expires_at:, max_total_ticks:, max_turns:, confirmation:)
      invalid! unless confirmation == CONFIRMATION &&
        [payment_reference_sha256, evidence_sha256].all? { |value| value.is_a?(String) && AiDialoguePaidPeriod::SHA.match?(value) } &&
        amount_minor.instance_of?(Integer) && amount_minor.between?(1, 9_007_199_254_740_991) &&
        currency.is_a?(String) && currency.match?(/\A[A-Z]{3}\z/) &&
        paid_at.is_a?(Time) && expires_at.is_a?(Time) &&
        max_total_ticks.instance_of?(Integer) &&
        max_total_ticks.between?(PostgresUsageLedger::REQUEST_TICKS, PostgresUsageLedger::USER_MONTHLY_TICKS) &&
        max_turns.instance_of?(Integer) && max_turns.between?(1, max_total_ticks / PostgresUsageLedger::REQUEST_TICKS)

      with_owner(actor, room) do |current|
        scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
        now = Time.current.utc
        invalid! unless paid_at <= now && expires_at > now && expires_at <= now + 31.days
        raise Conflict if AiDialoguePaidPeriod.exists?(owner_id: actor.id)
        period = AiDialoguePaidPeriod.create!(owner_id: actor.id, room_id: current.id, customer_id: scope.customer_id,
          payment_reference_sha256: payment_reference_sha256, evidence_sha256: evidence_sha256,
          amount_minor: amount_minor, currency: currency, paid_at: paid_at, starts_at: now, expires_at: expires_at,
          max_total_ticks: max_total_ticks, max_turns: max_turns)
        snapshot(:recorded, period)
      end
    rescue ActiveRecord::RecordNotUnique
      raise Conflict
    end

    # Historical exact owner can cancel after a kill switch or scope rotation.
    # Cancellation is immediate and terminal; never refund/release ledger holds.
    def cancel!(actor:, room:, expected_period_id:, confirmed:)
      invalid! unless confirmed.equal?(true) && expected_period_id.instance_of?(Integer) && expected_period_id.positive?
      with_owner(actor, room) do |current|
        period = AiDialoguePaidPeriod.find_by(id: expected_period_id, owner_id: actor.id, room_id: current.id)
        raise Errors::Unauthorized unless period
        raise Conflict if period.cancelled_at.present? || period.expires_at <= Time.current
        period.update!(cancelled_at: Time.current.utc)
        snapshot(:cancelled, period)
      end
    end

    # Caller already holds canonical room/user writer locks. The same
    # entitlement is rederived for each grant, claim, dispatch and Send.
    def self.current(actor:, room:, scope:, now: Time.current.utc)
      return unless scope && scope.owner_id == actor.id && scope.room_id == room.id
      period = AiDialoguePaidPeriod.find_by(owner_id: actor.id, room_id: room.id, customer_id: scope.customer_id)
      period if period&.current_at?(now)
    end

    private

    def with_owner(actor, room)
      raise Errors::Unauthorized unless Rails.env.production? && actor.is_a?(User) && actor.persisted? &&
        room.is_a?(Room) && room.persisted?
      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          raise Errors::Unauthorized unless current&.direct_message? &&
            User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)
          yield current
        end
      end
    end

    def snapshot(status, period)
      {status: status, period_id: period.id, starts_at: period.starts_at, expires_at: period.expires_at,
        max_total_ticks: period.max_total_ticks, max_turns: period.max_turns,
        paid_authorized: false, send_authorized: false}.freeze
    end

    def invalid!
      raise Errors::InvalidSelection, "Invalid or unconfirmed paid period."
    end
  end
end
