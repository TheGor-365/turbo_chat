# frozen_string_literal: true

module AiWorkspace
  # DIA5b: explicit synthetic setup authority, distinct from worker scope.
  # It can publish policy revisions but cannot grant peer consent, schedule
  # a worker, authorize a provider, reserve funds or send a message.
  # A bootstrap scope must not depend on an existing consent grant.
  class DialogueOfflineConfiguration
    ENV_KEY = "TURBO_CHAT_OFFLINE_DIALOGUE_CONFIG_SCOPE"
    FORMAT = /\A([1-9][0-9]{0,17}):([1-9][0-9]{0,17}):([1-9][0-9]{0,17}):([1-9][0-9]{0,17})\z/
    BASE_KEYS = %w[confirmed expected_revision mode].freeze
    ACTIVE_KEYS = %w[goal_revision max_duration_seconds max_spend_ticks max_turns schedule script].freeze
    OPTIONAL_KEYS = %w[instruction_revision knowledge_receipt].freeze
    MAX_INT = 2_147_483_647
    MAX_BIGINT = 9_223_372_036_854_775_807

    def read(actor:, room:)
      with_scope(actor, room) do |current, _peer|
        snapshot(DialoguePolicyStore.new.read(actor: actor, room: current), current, actor)
      end
    end

    def publish!(actor:, room:, payload:)
      with_scope(actor, room) do |current, peer|
        attributes = validated_attributes(payload, peer)
        store = DialoguePolicyStore.new
        previous = store.read(actor: actor, room: current)
        raise DialoguePolicyStore::Conflict unless previous.revision == attributes.fetch(:expected_revision)
        # Repeated OFF is a no-op; a previously stopped policy must use the
        # explicit Resume boundary, not generic configuration publication.
        if previous.off? && attributes[:mode] == "off"
          next snapshot(previous, current, actor)
        end
        if previous.off? && previous.revision.positive?
          raise Errors::InvalidSelection, "Explicit resume required."
        end
        published = store.publish!(actor: actor, room: current, **attributes)
        snapshot(published, current, actor)
      end
    end

    private

    def with_scope(actor, room)
      raise Errors::Unauthorized unless Rails.env.test? &&
        actor.is_a?(User) && actor.persisted? &&
        room.is_a?(Room) && room.persisted?
      raw = ENV[ENV_KEY]
      match = FORMAT.match(raw) if raw && raw.valid_encoding? && raw.bytesize <= 75
      ids = match&.captures&.map(&:to_i)
      raise Errors::Unauthorized unless ids && ids[0] == actor.id && ids[1] == room.id
      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message?
        Room.transaction(requires_new: true) do
          current.lock!
          members = current.participants.order(:id).lock.to_a
          own = members.find { |member| member.user_id == actor.id }
          peer = members.find { |member| member.user_id != actor.id }
          unless current.direct_message? && User.exists?(actor.id) && members.size == 2 &&
              own&.id == ids[2] && peer&.id == ids[3] &&
              ENV[ENV_KEY] == raw
            raise Errors::Unauthorized
          end
          yield current, peer
        end
      end
    end

    def validated_attributes(payload, peer)
      unless payload.instance_of?(Hash) && payload.keys.all? { |key| key.instance_of?(String) } &&
          payload["confirmed"] == true &&
          integer?(payload["expected_revision"], 0, MAX_INT - 1) &&
          DialoguePolicy::MODES.include?(payload["mode"])
        raise Errors::InvalidSelection
      end
      attrs = {expected_revision: payload.fetch("expected_revision"), mode: payload.fetch("mode"), confirmed: true}
      required = BASE_KEYS
      if attrs[:mode] == "off"
        raise Errors::InvalidSelection unless payload.keys.sort == required.sort
        return attrs
      end
      required = BASE_KEYS + ACTIVE_KEYS
      unless (required - payload.keys).empty? && (payload.keys - required - OPTIONAL_KEYS).empty?
        raise Errors::InvalidSelection
      end
      bounds = {"max_spend_ticks" => MAX_BIGINT, "max_turns" => MAX_INT,
        "max_duration_seconds" => MAX_INT, "goal_revision" => MAX_INT}
      bounds.each do |key, max|
        raise Errors::InvalidSelection unless integer?(payload[key], 1, max)
        attrs[key.to_sym] = payload.fetch(key)
      end
      schedule = payload["schedule"]
      unless schedule.instance_of?(Hash) && schedule.keys.all? { |key| key.instance_of?(String) } &&
          schedule.keys.sort == %w[timezone windows]
        raise Errors::InvalidSelection
      end
      instruction = payload["instruction_revision"]
      raise Errors::InvalidSelection unless instruction.nil? || integer?(instruction, 1, MAX_INT)
      attrs.merge(allowed_peer_ids: [peer.user_id], channel: DialogueConfiguration::CHANNEL,
        schedule: DialogueSchedule.new(timezone: schedule["timezone"], windows: schedule["windows"]),
        script: payload["script"], instruction_revision: instruction,
        knowledge_receipt: payload["knowledge_receipt"])
    end

    def integer?(value, min, max)
      value.instance_of?(Integer) && value.between?(min, max)
    end

    def snapshot(policy, room, actor)
      decision = :not_required
      unless policy.off?
        row = AiDialoguePolicyRevision.find_by!(room: room, user: actor, revision: policy.revision)
        event = row.ai_dialogue_consent_events.order(id: :desc).first
        decision = event.nil? ? :pending : (event.granted? ? :granted : :revoked)
      end
      {configured_mode: policy.mode, revision: policy.revision,
        max_spend_ticks: policy.max_spend_ticks, max_turns: policy.max_turns,
        max_duration_seconds: policy.max_duration_seconds, goal_revision: policy.goal_revision,
        peer_decision_at_revision: decision,
        explicit_resume_required: policy.off? && policy.revision.positive?,
        runtime_status: :unavailable, actual_auto_send_authorized: false,
        actual_spend_authorized: false, origin: :offline}.freeze
    end
  end
end
