# frozen_string_literal: true

require "digest"
require "json"

module AiWorkspace
  # DIA1b: append-only configuration and peer opt-in audit. No HTTP caller,
  # job, provider, ledger or Send integration. All checks remain offline.
  class DialoguePolicyStore
    class Conflict < StandardError; end
    class SourceExpired < Errors::InvalidSelection; end

    def read(actor:, room:)
      ActiveRecord::Base.uncached do
        current_room = authorized_room!(actor, room)
        latest(current_room, actor.id)&.snapshot ||
          DialoguePolicy.new(actor_id: actor.id, room_id: current_room.id)
      end
    end

    def publish!(actor:, room:, expected_revision:, mode:, confirmed:,
        allowed_peer_ids: [], max_spend_ticks: nil, max_turns: nil,
        max_duration_seconds: nil, goal_revision: nil, schedule: nil,
        channel: nil, instruction_revision: nil, knowledge_receipt: nil, script: nil)
      raise Errors::InvalidSelection unless confirmed == true &&
        expected_revision.instance_of?(Integer) && expected_revision >= 0

      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current_room = authorized_room!(actor, room)
          current = latest(current_room, actor.id)
          raise Conflict unless (current&.revision || 0) == expected_revision
          attributes = {room: current_room, user: actor, revision: expected_revision + 1, mode: mode}
          config = DialoguePolicy.new(actor_id: actor.id, room_id: current_room.id,
            revision: attributes[:revision], mode: mode, enabled_at: Time.current,
            allowed_peer_ids: allowed_peer_ids, max_spend_ticks: max_spend_ticks,
            max_turns: max_turns, max_duration_seconds: max_duration_seconds,
            goal_revision: goal_revision)
          unless config.off?
            membership = exact_membership!(current_room, actor.id, config.allowed_peer_ids)
            personal = PersonalEnablement.authorize!(actor: actor)
            RoomContextAccess.new.authorize!(room: current_room, actor: actor)
            raise Errors::InvalidSelection unless goal_current?(current_room, actor.id, goal_revision)
            configuration = build_configuration!(current_room, actor, schedule: schedule,
              channel: channel, instruction_revision: instruction_revision, knowledge_receipt: knowledge_receipt, script: script)
            attributes[:configuration] = configuration.to_storage
            attributes.merge!(actor_membership_id: membership.fetch(actor.id),
              peer_membership_id: membership.fetch(config.allowed_peer_ids.first),
              peer_id: config.allowed_peer_ids.first, enabled_at: config.enabled_at,
              max_spend_ticks: config.max_spend_ticks, max_turns: config.max_turns,
              max_duration_seconds: config.max_duration_seconds, goal_revision: config.goal_revision,
              personal_revision: personal.revision, context_fingerprint: context_fingerprint(current_room))
          end
          AiDialoguePolicyRevision.create!(attributes).snapshot
        end
      end
    end

    # Only the actual peer can record a decision for the current owner's
    # exact revision. A revoke does not require AI readiness.
    def record_peer_consent!(actor:, room:, owner_id:, expected_revision:,
        expected_event_id:, granted:, confirmed:)
      unless confirmed == true && [true, false].include?(granted) &&
          owner_id.instance_of?(Integer) && owner_id != actor&.id &&
          expected_revision.instance_of?(Integer) && expected_revision.positive? &&
          (expected_event_id.nil? || (expected_event_id.instance_of?(Integer) && expected_event_id.positive?))
        raise Errors::InvalidSelection
      end

      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current_room = authorized_room!(actor, room)
          record = latest(current_room, owner_id)
          raise Conflict unless record && record.revision == expected_revision
          unless record.mode != "off" && record.peer_id == actor.id
            raise Errors::Unauthorized
          end
          membership = exact_membership!(current_room, owner_id, [actor.id])
          raise Errors::Unauthorized unless membership.fetch(actor.id) == record.peer_membership_id &&
            membership.fetch(owner_id) == record.actor_membership_id
          event = latest_consent(record)
          raise Conflict unless event&.id == expected_event_id
          if granted
            owner = User.find_by(id: owner_id)
            raise Errors::ConsentRequired unless owner && current_dependencies?(record, owner, current_room) &&
              record.configuration && record.snapshot.configuration.script &&
              configuration_current?(record.snapshot.configuration, owner, current_room)
          end
          AiDialogueConsentEvent.create!(ai_dialogue_policy_revision: record, user: actor,
            membership_id: membership.fetch(actor.id), granted: granted).id
        end
      end
    end

    # The only persisted-policy eligibility entry point. Raw DIA1a remains
    # an isolated offline simulation; neither path can authorize dispatch.
    def check_current(actor:, room:, source_message_id:, expected_revision:)
      with_current_candidate(actor: actor, room: room, source_message_id: source_message_id,
        expected_revision: expected_revision) do |candidate, config, current_room|
        reason = DialogueRuntimeLimits.new.blocked_reason(policy: config, actor: actor,
          room: current_room, source_message_id: candidate.message_id)
        reason ? blocked(reason, config.revision) : candidate
      end
    end

    # A post-claim observation must not ask for a second reservation.
    # This result deliberately cannot equal the pre-reservation candidate.
    # Test only: no authority to dispatch, settle, retry or send.
    def observe_claim_dependencies(actor:, room:, source_message_id:, expected_revision:)
      return blocked(:offline_scope_required, nil) unless Rails.env.test?
      with_current_candidate(actor: actor, room: room, source_message_id: source_message_id,
        expected_revision: expected_revision) do |candidate, config, _current_room|
        DialogueEligibility::Decision.new(status: :observed, reason: :dependencies_current,
          policy_revision: config.revision, message_id: candidate.message_id).freeze
      end
    end

    private def with_current_candidate(actor:, room:, source_message_id:, expected_revision:)
      ActiveRecord::Base.uncached do
        current_room = authorized_room!(actor, room)
        record = latest(current_room, actor.id)
        revision = record&.revision || 0
        return blocked(:stale_policy, revision) unless expected_revision.eql?(revision)
        config = record&.snapshot || DialoguePolicy.new(actor_id: actor.id, room_id: current_room.id)
        if record && !config.off?
          return blocked(:policy_dependencies_changed, revision) unless current_dependencies?(record, actor, current_room)
          return blocked(:configuration_required, revision) unless config.configuration
          return blocked(:script_required, revision) unless config.configuration.script
          event = latest_consent(record)
          unless event&.granted? && event.user_id == record.peer_id &&
              event.membership_id == record.peer_membership_id
            return blocked(:automation_consent_required, revision)
          end
          unless configuration_current?(config.configuration, actor, current_room)
            return blocked(:configuration_dependencies_changed, revision)
          end
        end
        candidate = DialogueEligibility.new.check(policy: config, actor: actor, room: current_room,
          source_message_id: source_message_id, expected_revision: expected_revision)
        return candidate unless candidate.status == :dry_run_candidate

        yield candidate, config, current_room
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      blocked(:permission_required, nil)
    end

    # Synthetic offline preview only, bound to the current persisted revision.
    # No client facts become evidence and no message body is used as input.
    def simulate_script(actor:, room:, source_message_id:, expected_revision:, expected_script_sha256:, facts:)
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current_room = authorized_room!(actor, room)
          decision = check_current(actor: actor, room: current_room, source_message_id: source_message_id,
            expected_revision: expected_revision)
          # Expose only this actionable, canonical denial to the scoped
          # synthetic preview. Other permission/limit errors stay generic.
          if decision.reason == :event_expired
            record = latest(current_room, actor.id)
            raise Conflict unless record&.revision == expected_revision
            script = record.snapshot.configuration&.script
            raise Errors::InvalidSelection unless script && expected_script_sha256 == script.sha256
            raise SourceExpired
          end
          raise Errors::InvalidSelection unless decision.status == :dry_run_candidate
          record = latest(current_room, actor.id)
          raise Conflict unless record&.revision == expected_revision
          script = record.snapshot.configuration&.script
          raise Errors::InvalidSelection unless script && expected_script_sha256 == script.sha256
          script.evaluate(facts: facts)
        end
      end
    end

    private

    def authorized_room!(actor, room)
      unless actor.is_a?(User) && actor.persisted? && User.exists?(actor.id) &&
          room.is_a?(Room) && room.persisted?
        raise Errors::Unauthorized
      end
      current = Room.find_by(id: room.id)
      raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)
      current
    end

    def latest(room, user_id)
      AiDialoguePolicyRevision.where(room_id: room.id, user_id: user_id).order(revision: :desc).first
    end

    def latest_consent(record)
      record.ai_dialogue_consent_events.order(id: :desc).first
    end

    def exact_membership!(room, actor_id, peer_ids)
      rows = room.participants.pluck(:user_id, :id)
      unless peer_ids.size == 1 && rows.size == 2 &&
          rows.map(&:first).sort == [actor_id, peer_ids.first].sort
        raise Errors::Unauthorized
      end
      rows.to_h
    end

    def goal_current?(room, user_id, revision)
      AiConversationGoal.exists?(room: room, user_id: user_id, active: true, revision: revision)
    end

    def context_fingerprint(room)
      rows = AiRoomContextConsent.where(room_id: room.id).order(:user_id, :id)
        .pluck(:id, :user_id, :granted_at, :revoked_at, :updated_at)
      data = rows.map { |id, user, *times| [id, user, *times.map { |time| time&.utc&.iso8601(6) }] }
      Digest::SHA256.hexdigest(JSON.generate(data))
    end

    def current_dependencies?(record, actor, room)
      membership = exact_membership!(room, actor.id, [record.peer_id])
      return false unless membership.fetch(actor.id) == record.actor_membership_id &&
        membership.fetch(record.peer_id) == record.peer_membership_id
      PersonalEnablement.authorize!(actor: actor, expected_revision: record.personal_revision)
      RoomContextAccess.new.authorize!(room: room, actor: actor)
      goal_current?(room, actor.id, record.goal_revision) &&
        context_fingerprint(room) == record.context_fingerprint
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      false
    end

    def build_configuration!(room, actor, schedule:, channel:, instruction_revision:, knowledge_receipt:, script:)
      # Do not silently adopt a newer instruction or an unreviewed Knowledge
      # revision. Existing canonical validators enforce text and source ACL.
      instruction = nil
      unless instruction_revision.nil?
        raise Errors::InvalidSelection unless instruction_revision.instance_of?(Integer) && instruction_revision.positive?
        instruction = RoomInstructionGoal.load!(room: room, actor: actor, expected_revision: instruction_revision)
      end
      script = DialogueScript.new(script)
      configuration = DialogueConfiguration.new(schedule: schedule, channel: channel,
        instruction_revision: instruction_revision, instruction_sha256: instruction&.sha256,
        knowledge_receipt: knowledge_receipt, script: script)
      raise Errors::InvalidSelection unless configuration_current?(configuration, actor, room)
      configuration
    end

    def configuration_current?(configuration, actor, room)
      if configuration.instruction_revision
        instruction = RoomInstructionGoal.load!(room: room, actor: actor,
          expected_revision: configuration.instruction_revision)
        return false unless instruction.sha256 == configuration.instruction_sha256
      end
      if configuration.knowledge_receipt
        KnowledgeAssets.new.revalidate!(room: room, actor: actor, receipt: configuration.knowledge_receipt)
      end
      true
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      false
    end

    def blocked(reason, revision)
      DialogueEligibility::Decision.new(status: :blocked, reason: reason,
        policy_revision: revision).freeze
    end
  end
end
