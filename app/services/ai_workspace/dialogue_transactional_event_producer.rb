# frozen_string_literal: true

module AiWorkspace
  # One transactional outbox for offline planning and explicitly armed
  # product preview intake. No new queue, provider, ledger or Send.
  # Live intake is a separately scoped production-only append, not a
  # provider or Send capability; preview authority cannot cross over.
  class DialogueTransactionalEventProducer
    def self.scoped?(message, scope = DialogueOfflineScope.current)
      offline_scoped?(message, scope) || product_scoped?(message)
    end

    def self.offline_scoped?(message, scope)
      scope && message.new_record? && message.room_id == scope.room_id &&
        !message.ai_assisted? && [nil, "manual"].include?(message.origin) &&
        (message.user_id != scope.actor_id || Rails.env.test?)
    end

    def self.product_preview?
      Rails.env.test? || Rails.env.development?
    end

    def self.product_scoped?(message)
      scope = DialoguePilotScope.current
      permitted = product_preview? || (scope && message.room_id == scope.room_id &&
        [scope.owner_id, scope.customer_id].include?(message.user_id))
      permitted && message.new_record? && message.room_id.present? &&
        message.has_attribute?(:ai_assisted) && message.has_attribute?(:origin) &&
        !message.ai_assisted? && [nil, "manual"].include?(message.origin) &&
        product_schema_ready? &&
        Room.where(id: message.room_id, is_private: true, kind: [nil, "direct_message"]).exists?
    end

    # The current model code also runs during historical migration drills.
    # No product authority exists before the activation and journal-binding
    # migrations are present. Inspect the actual connection, not a cached
    # model column list that can outlive a migration. Never rescue real
    # database/write failures once the schema is ready.
    def self.product_schema_ready?
      Message.connection_pool.with_connection do |db|
        # PostgreSQL bigint columns have Active Record logical type
        # :integer, not :bigint. This is a migration-presence guard, not
        # type validation; the canonical schema and upgrade drill check DDL.
        db.data_source_exists?("ai_dialogue_intake_activation_events") &&
          db.data_source_exists?("ai_dialogue_simulations") &&
          db.column_exists?("ai_dialogue_simulations", :activation_event_id)
      end
    end

    def persist(message:)
      scope = DialogueOfflineScope.current
      offline = self.class.offline_scoped?(message, scope)
      product = self.class.product_scoped?(message)
      return yield unless offline || product

      # Start BEFORE Active Record enrolls the source in its save
      # transaction. An around_create savepoint is too late to own all
      # after_commit registrations (notably the notification callback).
      # Lock before INSERT to avoid FK lock upgrades against peer writers.
      Message.transaction(requires_new: true) do
        # Lock before INSERT even when no product activation exists yet:
        # publication/activation and a new human source must serialize.
        room = Room.lock.find_by(id: message.room_id)
        result = yield
        if result && room && message.persisted?
          if offline
            if message.user_id == scope.actor_id
              stop_for_manual_reply!(scope, room)
            else
              capture!(message, scope, room)
            end
          end
          capture_product!(message, room) if product
        end
        result
      end
    end

    private

    # Re-derive current owners from the persisted DM, never caller IDs or
    # an offline environment scope. A human owner reply pauses only that
    # owner's exact activation; it may also be the other owner's inbound.
    def capture_product!(message, room)
      preview = self.class.product_preview?
      scope = DialoguePilotScope.current unless preview
      return unless room.direct_message? && (preview || scope&.room_id == room.id)
      ActiveRecord::Base.uncached do
        ids = room.participants.order(:user_id).pluck(:user_id)
        next unless ids.size == 2 && ids.uniq.size == 2 && ids.include?(message.user_id)
        next unless preview || ids == [scope.owner_id, scope.customer_id].sort
        store = DialoguePolicyStore.new
        ids.each do |id|
          next unless preview || id == scope.owner_id
          actor = User.find_by(id: id)
          next unless actor
          row = AiDialoguePolicyRevision.where(room: room, user_id: id).order(revision: :desc).first
          next unless row&.product_setup? && row.pilot_live? == !preview
          activation = AiDialogueIntakeActivationEvent.where(ai_dialogue_policy_revision: row).order(id: :desc).first
          next unless activation&.enabled?
          if id == message.user_id
            # Pause remains available after a stale grant/goal. Do not
            # rewrite historical runs or publish a fresh policy.
            setter = preview ? :set_product_intake_activation! : :set_pilot_intake_activation!
            store.public_send(setter, actor: actor, room: room,
              expected_revision: row.revision, expected_consent_event_id: activation.consent_event_id,
              expected_activation_event_id: activation.id, enabled: false, confirmed: true)
          else
            capture_product_inbound!(message, actor, room, row, activation, store, live: !preview)
          end
        end
      end
    end

    def capture_product_inbound!(message, actor, room, row, activation, store, live:)
      observer = live ? :observe_pilot_armed_inbound : :observe_armed_product_inbound
      observation = store.public_send(observer, actor: actor, room: room,
        source_message_id: message.id, expected_revision: row.revision,
        expected_activation_event_id: activation.id)
      # Expected eligibility/capacity blocks do not block ordinary chat.
      # Journal write failures are NOT swallowed; they abort source INSERT.
      return unless observation.status == :event_observed
      intake = live ? :accept_pilot_inbound! : :accept_product_inbound!
      DialogueSimulationJournal.new.public_send(intake, actor: actor, room: room,
        source_message_id: message.id, expected_revision: row.revision,
        expected_activation_event_id: activation.id, expected_consent_event_id: activation.consent_event_id,
        expected_source_version: observation.source_version)
    rescue Errors::InvalidSelection, Errors::Unauthorized, Errors::ConsentRequired
      nil
    end

    # A real manual message in the synthetic test scope takes priority
    # over every pending automatic action in the old policy. Its INSERT
    # and OFF barrier commit together under the same room lock as claims.
    # No new policy is published on failed saves or stale scope.
    def stop_for_manual_reply!(scope, room)
      return unless Rails.env.test? && DialogueOfflineScope.current == scope
      actor = User.find_by(id: scope.actor_id)
      return unless actor && room.direct_message? && room.accessible_to?(actor)

      ActiveRecord::Base.uncached do
        # A stale offline scope must never block or mutate product intake.
        row = AiDialoguePolicyRevision.where(room: room, user: actor).order(revision: :desc).first
        next if row&.product_setup?
        store = DialoguePolicyStore.new
        policy = store.read(actor: actor, room: room)
        return unless policy.revision == scope.revision && !policy.off?
        store.publish!(actor: actor, room: room, expected_revision: policy.revision,
          mode: "off", confirmed: true)
      end
    end

    def capture!(message, scope, room)
      actor = User.find_by(id: scope.actor_id)
      return unless actor && room.direct_message? && room.accessible_to?(actor)

      ActiveRecord::Base.uncached do
        # Expected eligibility rejection must not leave a partial journal.
        # Unexpected database failures propagate to abort the scoped source
        # write, rather than acknowledge a message with a lost queue entry.
        Message.transaction(requires_new: true) do
          next unless DialogueOfflineScope.current_policy(scope, actor, room)
          intake = DialogueInboundIntake.new
          receipt = intake.capture(actor: actor, room: room, source_message_id: message.id,
            expected_revision: scope.revision, confirmed: true)
          next unless receipt.consent_event_id == scope.consent_event_id &&
            receipt.source_version == message.updated_at.utc.iso8601(6)
          intake.accept!(actor: actor, room: room, receipt: receipt)
        end
      end
    rescue Errors::InvalidSelection, Errors::Unauthorized, Errors::ConsentRequired
      nil
    end
  end
end
