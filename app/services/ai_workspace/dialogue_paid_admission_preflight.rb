# frozen_string_literal: true

module AiWorkspace
  # Read-only prerequisite aggregation for future real Suggest admission.
  # No caller-supplied evidence, capability, grant, reservation or network.
  # Even complete metadata is not account billing or owner authorization.
  class DialoguePaidAdmissionPreflight
    def observe(actor:, room:)
      return blocked(:permission_required) unless actor.is_a?(User) && actor.persisted? &&
        room.is_a?(Room) && room.persisted?

      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          current = Room.lock.find_by(id: room.id)
          next blocked(:permission_required) unless current&.direct_message? &&
            current.accessible_to?(actor) && User.lock("FOR NO KEY UPDATE").find_by(id: actor.id)

          store = DialoguePolicyStore.new
          scope = {actor: actor, room: current}
          activation = store.observe_product_intake_activation(**scope)
          next blocked(activation.reason) unless activation.status == :armed
          capacity = store.observe_product_financial_readiness(**scope)
          next blocked(capacity.reason) unless capacity.status == :capacity_observed &&
            capacity.revision == activation.revision && capacity.mode == "suggest"

          profile = DialogueProviderProfileStore.new.observe_current
          missing = []
          missing << :provider_identity_or_model_access unless profile[:status] == :verified &&
            profile[:provider_identity_verified] == true && profile[:model_access_verified] == true
          # No authoritative implementation exists for these gates yet.
          # Never accept a profile snapshot's booleans, a test grant, a
          # published tariff, or local ledger headroom as their substitutes.
          missing.concat([:account_billing_and_cap, :exact_tokenization_and_framing,
            :effective_pricing_and_fees, :privacy_retention_and_region, :explicit_live_owner_grant])
          blocked(:live_admission_unavailable, missing: missing, profile_status: profile[:status])
        end
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection, ActiveRecord::RecordNotFound
      blocked(:permission_or_dependency_unavailable)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid, Errors::BudgetExceeded
      blocked(:usage_or_configuration_unavailable)
    end

    private

    def blocked(reason, missing: [], profile_status: nil)
      {status: :blocked, reason: reason, missing: missing.freeze, profile_status: profile_status,
        paid_authorized: false, send_authorized: false}.freeze
    end
  end
end
