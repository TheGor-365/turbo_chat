# frozen_string_literal: true

require "digest"
require "json"

module AiWorkspace
  # S3, stage one: an immutable, provider-free generation preflight.
  # This is NOT a spend permit. The eventual dispatch must repeat ACL,
  # consent, goal/source version and budget checks immediately before use.
  class GenerationOrchestrator
    MODES = %w[beautify answer auto_reply].freeze

    Request = Struct.new(:mode, :actor, :room, :draft_text, :request_id,
      :confirmed, :preset_id, :target_locale, :writing_language, :writing_tone,
      :hint, :expected_goal_revision, :goal_source, :source_token, :selected_ids,
      :reply_target_id, :writing_overrides, :knowledge_ids,
      keyword_init: true)

    Plan = Struct.new(:mode, :request_id, :room_id, :actor_id, :source,
      :source_ids, :prepared, :goal_snapshot, :preferences,
      :preference_source, :shared_revision,
      :participant_ids, :consent_fingerprint, :knowledge,
      :provider_called, :budget_reserved, :message_sent,
      keyword_init: true)

    def initialize(own_draft: OwnDraftPreflight.new,
      context_builder: nil, access: RoomContextAccess.new)
      @own_draft = own_draft
      @context_builder = context_builder || ReplyContextBuilder.new(access: access)
      @access = access
    end

    def prepare(request:)
      prepare_plan(request: request, verify_personal: true)
    end

    # Only for validating previously issued, human-reviewed Answer proofs.
    # This path cannot dispatch, reserve budget, or produce new output.
    def revalidate_answer_proof(request:)
      raise Errors::InvalidSelection unless request.is_a?(Request) && request.mode == "answer"
      prepare_plan(request: request, verify_personal: false)
    end

    private

    def prepare_plan(request:, verify_personal:)
      unless request.is_a?(Request) && MODES.include?(request.mode) &&
          request.request_id.is_a?(String) &&
          request.request_id.match?(LocalBudgetLedger::REQUEST_ID) &&
          request.draft_text.instance_of?(String)
        raise Errors::InvalidSelection, "Invalid generation request."
      end

      # A policy or a selected mode cannot activate unattended processing.
      raise Errors::ProviderUnavailable, "Automatic replies are disabled." if request.mode == "auto_reply"
      raise Errors::ConsentRequired, "Confirm this request." unless request.confirmed == "1"
      actor, room = request.actor, request.room
      unless actor&.persisted? && room&.persisted? && room.reload.accessible_to?(actor)
        raise Errors::Unauthorized, "Conversation unavailable."
      end

      PersonalEnablement.authorize!(actor: actor) if verify_personal

      if request.mode == "beautify"
        prepare_beautify(request, actor, room)
      else
        prepare_answer(request, actor, room)
      end
    end

    def plan(request, actor, room, source:, source_ids:, prepared:, goal: nil, knowledge: nil)
      resolved = WritingPreferenceResolver.for(user: actor, room: room)
      Plan.new(mode: request.mode, request_id: request.request_id,
        room_id: room.id, actor_id: actor.id, source: source,
        source_ids: source_ids.freeze, prepared: prepared,
        goal_snapshot: goal&.public_snapshot&.freeze,
        preferences: resolved.effective, preference_source: resolved.source,
        shared_revision: (resolved.source == "shared" ? resolved.shared_revision : 0),
        participant_ids: (request.mode == "answer" ? room.participants.distinct.pluck(:user_id).sort.freeze : [].freeze),
        consent_fingerprint: (request.mode == "answer" ? consent_fingerprint(room) : nil),
        knowledge: knowledge,
        provider_called: false, budget_reserved: false, message_sent: false).freeze
    end

    def prepare_beautify(request, actor, room)
      unless request.draft_text.strip.present? && request.hint.nil? &&
          request.writing_overrides.nil? &&
          request.expected_goal_revision.nil? && request.source_token.nil? &&
          request.selected_ids.nil? && request.knowledge_ids.nil?
        raise Errors::InvalidSelection, "Beautify requires one human draft."
      end
      prepared = @own_draft.prepare(actor: actor, room: room,
        draft_text: request.draft_text, preset_id: request.preset_id,
        target_locale: request.target_locale, approved_preview: true,
        writing_language: request.writing_language, writing_tone: request.writing_tone)
      raise Errors::InvalidSelection, "Sensitive draft data." unless prepared.rows.first.warnings.empty?
      plan(request, actor, room, source: "own_draft", source_ids: [], prepared: prepared)
    end

    def prepare_answer(request, actor, room)
      ActiveRecord::Base.uncached do
        prepare_answer_uncached(request, actor, room)
      end
    end

    def prepare_answer_uncached(request, actor, room)
      unless request.draft_text.strip.empty? && room.is_private? &&
          request.preset_id.nil? && request.target_locale.nil? &&
          request.writing_language.nil? && request.writing_tone.nil? &&
          request.expected_goal_revision.is_a?(Integer) && request.expected_goal_revision.positive?
        raise Errors::InvalidSelection, "Answer requires an empty editor and current goal."
      end
      AnswerRequestPreferences.parse!(request.writing_overrides) unless request.writing_overrides.nil?
      goal = current_goal!(request, actor, room)
      if !request.knowledge_ids.nil? &&
          (request.goal_source != "room_instructions" || !KnowledgeAssets.valid_ids?(request.knowledge_ids))
        raise Errors::InvalidSelection, "Invalid knowledge selection."
      end
      note = ContextReplyPromptV1.validate_hint!(request.hint)
      @access.authorize!(room: room, actor: actor)
      initial_grant_revision = consent_fingerprint(room)
      selected = if SourceSelection.explicit_token?(request.source_token)
        raise Errors::InvalidSelection unless request.goal_source == "room_instructions"
        bounded = @context_builder.build_selected(room: room, actor: actor,
          hint: note, selected_ids: request.selected_ids)
        SourceSelection.apply_explicit!(room: room, actor: actor, bundle: bounded,
          hint: note, source_token: request.source_token, selected_ids: request.selected_ids,
          access: @access)
      else
        bounded = @context_builder.build(room: room, actor: actor, hint: note)
        SourceSelection.apply!(room: room, actor: actor, bundle: bounded,
          hint: note, source_token: request.source_token, selected_ids: request.selected_ids,
          access: @access)
      end
      if request.reply_target_id
        unless request.reply_target_id.instance_of?(Integer) &&
            selected.rows.any? { |row|
              row.message_id == request.reply_target_id && row.speaker != "you"
            }
          raise Errors::InvalidSelection, "Selected reply target is not an authorized incoming message."
        end
      end

      # The preview is not an authority: invalidate it on a concurrent
      # membership/consent or personal goal revision change.
      @access.authorize!(room: room.reload, actor: actor)
      # Reauthorize the exact selected sources, not only room membership.
      SourceSelection.apply!(room: room, actor: actor, bundle: selected, hint: note, access: @access)
      goal = current_goal!(request, actor, room)
      knowledge = if request.knowledge_ids
        KnowledgeAssets.new.prepare!(room: room, actor: actor, ids: request.knowledge_ids)
      end
      KnowledgeInputV1.build!(snapshot: knowledge, ids: request.knowledge_ids, history: selected)
      result = plan(request, actor, room, source: "bounded_room_context",
        source_ids: selected.source_ids, prepared: selected, goal: goal, knowledge: knowledge)
      unless result.consent_fingerprint == initial_grant_revision &&
          consent_fingerprint(room) == initial_grant_revision
        raise Errors::InvalidSelection, "Context permissions changed during preparation."
      end
      result
    end

    # Capture current grants, including their revisions. Revoking and granting
    # permission again during a provider round trip must invalidate that output
    # even when the final boolean returns to 'ready'. This is metadata only:
    # no consent records or timestamps are placed in the model input.
    def consent_fingerprint(room)
      ids = room.participants.distinct.pluck(:user_id).sort
      rows = AiRoomContextConsent.where(room_id: room.id, user_id: ids).index_by(&:user_id)
      snapshot = ids.map do |id|
        record = rows[id]
        [id, record&.granted_at&.utc&.iso8601(6),
          record&.revoked_at&.utc&.iso8601(6),
          record&.updated_at&.utc&.iso8601(6)]
      end
      Digest::SHA256.hexdigest(JSON.generate(snapshot))
    end

    def current_goal!(request, actor, room)
      if request.goal_source == "room_instructions"
        return RoomInstructionGoal.load!(room: room, actor: actor,
          expected_revision: request.expected_goal_revision)
      end
      raise Errors::InvalidSelection, "Invalid goal source." unless request.goal_source.nil?
      goal = AiConversationGoal.find_by(room: room, user: actor, active: true)
      unless goal && goal.revision == request.expected_goal_revision
        raise Errors::InvalidSelection, "Personal goal is absent or stale."
      end
      goal
    end
  end
end
