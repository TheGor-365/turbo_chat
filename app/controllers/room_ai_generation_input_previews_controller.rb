# frozen_string_literal: true

# S3: an explicit per-room dry-run of the server-owned input contract.
# Never calls a provider, reserves budget, creates a message or triggers Send.
# Private source excerpts are returned ONLY to a currently authorized member
# only for authors with current individual history grants.
class RoomAiGenerationInputPreviewsController < ApplicationController
  before_action :authenticate_user!
  before_action :load_authorized_room!
  before_action :limit_previews

  def create
    AiWorkspace::ProductionPilot.authorize!(actor: current_user)
    raw = params[:preview]
    return head :unprocessable_entity unless raw.is_a?(ActionController::Parameters)
    mode = raw[:mode]
    return head :unprocessable_entity unless %w[answer beautify].include?(mode)
    working_copy = raw[:working_copy] == true
    translation = mode == "beautify" && raw[:preset_id] == "translate_preserving_tone"
    # Translation is an explicit own-working-copy operation, never a saved
    # style or a contextual preview. Reject even null conflicting options.
    if translation
      return head :unprocessable_entity unless working_copy && !raw.key?(:contextual) &&
        raw[:target_locale].instance_of?(String) &&
        AiWorkspace::PresetDefinition::LOCALES.include?(raw[:target_locale]) &&
        !raw.key?(:writing_language) && !raw.key?(:writing_tone)
    elsif raw.key?(:target_locale)
      return head :unprocessable_entity
    end
    if raw.key?(:working_copy)
      return head :unprocessable_entity unless working_copy && mode == "beautify" &&
        !raw.key?(:contextual) && (translation ||
          %w[preset_id writing_language writing_tone].all? { |key| raw[key].instance_of?(String) })
      return head :service_unavailable unless AiWorkspace::ManualDraftGeneration.enabled?
    end
    # Public membership alone does not authorize any historical context.
    return head :forbidden unless @room.is_private? || working_copy
    if Rails.env.production?
      available = mode == "answer" ? AiWorkspace::AnswerGeneration.live_enabled? : AiWorkspace::ManualDraftGeneration.enabled?
      return head :service_unavailable unless available
    end
    allowed = mode == "answer" ?
      %w[draft_text expected_goal_revision goal_source mode source_token selected_ids reply_target_id writing_overrides knowledge_ids] :
      %w[draft_text mode preset_id writing_language writing_tone contextual working_copy target_locale knowledge_ids selected_ids instruction_revision]
    return head :unprocessable_entity unless raw.keys.all? { |key| allowed.include?(key) } &&
      raw.keys.include?("mode") && raw.keys.include?("draft_text")
    draft = raw[:draft_text]
    return head :unprocessable_entity unless draft.instance_of?(String)
    revision = raw[:expected_goal_revision]
    if mode == "answer"
      return head :unprocessable_entity unless revision.is_a?(Integer) &&
        revision.between?(1, 1_000_000_000) && raw.key?(:expected_goal_revision)
      return head :unprocessable_entity unless [nil, "room_instructions"].include?(raw[:goal_source])
      if raw.key?(:knowledge_ids)
        return head :unprocessable_entity unless raw[:goal_source] == "room_instructions" &&
          AiWorkspace::KnowledgeAssets.valid_ids?(raw[:knowledge_ids])
      end
      selection = raw.key?(:source_token) || raw.key?(:selected_ids)
      return head :unprocessable_entity if raw.key?(:reply_target_id) && !selection
      return head :unprocessable_entity if raw.key?(:source_token) && !raw.key?(:reply_target_id)
      if selection
        return head :unprocessable_entity unless raw[:selected_ids].is_a?(Array) &&
          raw[:selected_ids].length.between?(1, AiWorkspace::ReplyContextBuilder::MAX_MESSAGES) &&
          raw[:selected_ids].all? { |id| id.instance_of?(Integer) && id.positive? } &&
          raw[:selected_ids].uniq.length == raw[:selected_ids].length
        if raw.key?(:source_token)
          return head :unprocessable_entity unless raw[:source_token].is_a?(String) &&
            raw[:source_token].bytesize.between?(1, AiWorkspace::SourceSelection::MAX_TOKEN_BYTES)
        else
          # Raw historical IDs are accepted ONLY at the provider-free canonical
          # Answer preview. The paid route still requires both signed receipts.
          return head :unprocessable_entity unless raw[:goal_source] == "room_instructions"
        end
      end
      if raw.key?(:reply_target_id)
        return head :unprocessable_entity unless raw[:reply_target_id].instance_of?(Integer) &&
          raw[:reply_target_id].positive?
      end
    else
      if raw.key?(:instruction_revision)
        return head :unprocessable_entity unless raw[:contextual] == true &&
          raw[:instruction_revision].instance_of?(Integer) && raw[:instruction_revision].between?(1, 1_000_000_000)
      end
      if raw.key?(:selected_ids)
        return head :unprocessable_entity unless raw[:contextual] == true &&
          AiWorkspace::KnowledgeAssets.valid_ids?(raw[:selected_ids])
      end
      if raw.key?(:knowledge_ids)
        return head :unprocessable_entity unless raw[:contextual] == true &&
          AiWorkspace::KnowledgeAssets.valid_ids?(raw[:knowledge_ids])
      end
      return head :unprocessable_entity if raw.key?(:expected_goal_revision) ||
        raw.key?(:goal_source)
    end

    delta = AiWorkspace::AnswerRequestPreferences.from_params!(raw[:writing_overrides]) if raw.key?(:writing_overrides)
    request = AiWorkspace::GenerationOrchestrator::Request.new(
      mode: mode, actor: current_user, room: @room, draft_text: draft,
      request_id: SecureRandom.uuid, confirmed: "1",
      preset_id: (mode == "beautify" ? raw[:preset_id].presence || "polish_clarity" : nil),
      target_locale: (translation ? raw[:target_locale] : nil),
      writing_language: (mode == "beautify" ? raw[:writing_language] : nil),
      writing_tone: (mode == "beautify" ? raw[:writing_tone] : nil),
      expected_goal_revision: revision,
      goal_source: raw[:goal_source],
      source_token: (mode == "answer" ? raw[:source_token] : nil),
      selected_ids: (mode == "answer" ? raw[:selected_ids] : nil),
      reply_target_id: (mode == "answer" ? raw[:reply_target_id] : nil),
      writing_overrides: delta, knowledge_ids: (mode == "answer" ? raw[:knowledge_ids] : nil)
    )
    if raw.key?(:contextual)
      return head :unprocessable_entity unless mode == "beautify" && raw[:contextual] == true
      return head :service_unavailable unless AiWorkspace::ManualDraftGeneration.contextual_enabled?
      return render_contextual_preview(request, knowledge_ids: raw[:knowledge_ids], selected_ids: raw[:selected_ids],
        instruction_revision: raw[:instruction_revision])
    end
    personal_revision = AiWorkspace::PersonalEnablement.authorize!(actor: current_user).revision
    access = AiWorkspace::RoomContextAccess::Independent.new
    planner = AiWorkspace::GenerationOrchestrator.new(access: access)
    if mode == "answer" && raw.key?(:selected_ids) && !raw.key?(:source_token)
      AiWorkspace::RoomInstructionGoal.load!(room: @room, actor: current_user,
        expected_revision: revision)
      historical = AiWorkspace::ReplyContextBuilder.new(access: access).build_selected(
        room: @room, actor: current_user, selected_ids: request.selected_ids, hint: "")
      # Only this free route can resolve the target from an exact ID list.
      # The signed/paid routes still require the returned explicit target.
      request.reply_target_id ||= historical.rows.reverse.find { |row| row.speaker != "you" }.message_id
      request.source_token = AiWorkspace::SourceSelection.issue_explicit!(
        room: @room, actor: current_user, bundle: historical, hint: "", access: access)
    end
    plan = planner.prepare(request: request)
    compiled = AiWorkspace::GenerationInputContract.build!(
      plan: plan, request: request)

    # Repeat the actual authority gate before serializing any excerpts.
    if mode == "answer"
      access.authorize!(
        room: @room.reload, actor: current_user)
      latest = if raw[:goal_source] == "room_instructions"
        AiWorkspace::RoomInstructionGoal.load!(room: @room, actor: current_user,
          expected_revision: compiled.goal_revision)
      else
        AiConversationGoal.find_by(room: @room, user: current_user, active: true)
      end
      raise AiWorkspace::Errors::InvalidSelection unless latest &&
        latest.revision == compiled.goal_revision &&
        latest.public_snapshot == plan.goal_snapshot
    end

    # T1: inspect the SAME compiled input that the server would use, rather
    # than a second client-owned or speculative prompt/settings representation.
    payload = JSON.parse(compiled.user_content)
    context = if mode == "answer"
      bundle = plan.prepared
      { policy: "bounded_room_context", candidate_limit: nil,
        candidate_batch_size: AiWorkspace::ReplyContextBuilder::CANDIDATE_BATCH_SIZE,
        scanned: bundle.scanned_messages, included: bundle.rows.size,
        omitted_within_scan: bundle.omitted, truncated: bundle.rows.count(&:truncated),
        max_messages: AiWorkspace::ReplyContextBuilder::MAX_MESSAGES,
        max_context_chars: AiWorkspace::ReplyContextBuilder::MAX_CONTEXT_CHARS,
        reply_to_ref: payload.fetch("reply_to_ref"),
        full_history_covered: false,
        capacity: AiWorkspace::KnowledgeInputV1.capacity(history: bundle,
          knowledge_rows: payload.fetch("knowledge_sources", [])) }
    else
      { policy: "own_draft_only", scanned: 0, included: 0,
        omitted_within_scan: 0, truncated: 0, full_history_covered: false }
    end
    effective = {
      schema_version: 1, task: payload.fetch("task"),
      preference_origin: plan.preference_source,
      writing_preferences: payload.fetch("writing_preferences"),
      one_shot_options: (mode == "beautify" ? {
        preset_id: payload.fetch("preset_id"),
        preset_version: payload.fetch("preset_version"),
        writing_language: plan.prepared.writing_language,
        writing_tone: plan.prepared.writing_tone
      } : nil),
      room_goal_revision: compiled.goal_revision,
      goal_editable: (mode == "answer" && RoomAiInstructionRevision.can_edit?(room: @room, user: current_user)),
      context: context,
      provider_called: false, budget_reserved: false,
      estimated_cost_usd: nil,
      on_paid_request_reservation_usd: "0.100000",
      separate_manual_send_required: true
    }
    if compiled.knowledge_ids
      effective[:knowledge] = { selected: compiled.knowledge_ids.size,
        included: compiled.knowledge_ids.size, characters: plan.knowledge.rows.sum { |row| row.text.length },
        combined_max_characters: AiWorkspace::ReplyContextBuilder::MAX_CONTEXT_CHARS,
        combined_max_sources: AiWorkspace::ReplyContextBuilder::MAX_MESSAGES }
    end
    if translation
      effective[:one_shot_options][:target_locale] = plan.prepared.target_locale
    end
    if compiled.writing_overrides
      effective[:writing_overrides] = compiled.writing_overrides
      effective[:saved_writing_preferences] = plan.preferences
    end
    # This is the actual own-draft transport compiler, not the illustrative
    # orchestration JSON envelope. Project only code-owned rules and settings;
    # never expose headers, body, credentials or an authorization token.
    transport = if mode == "beautify"
      AiWorkspace::Providers::XaiResponses.compile_own_draft(plan.prepared)
    else
      AiWorkspace::Providers::XaiResponses.compile_answer(compiled)
    end
    effective[:request_envelope] = transport.fetch(:request_envelope)
    if mode == "beautify"
      effective[:provider_request] = {
        model: transport.fetch(:model),
        request_metadata: transport.fetch(:request_metadata)
      }
    end
    source_token = if mode == "answer"
      request.source_token || AiWorkspace::SourceSelection.issue(
        room: @room, actor: current_user, bundle: plan.prepared, hint: "", access: access)
    end
    if mode == "answer"
      fresh_plan = planner.prepare(request: request)
      fresh_input = AiWorkspace::GenerationInputContract.build!(
        plan: fresh_plan, request: request)
      raise AiWorkspace::Errors::InvalidSelection unless
        fresh_input.fingerprint == compiled.fingerprint
    end
    if working_copy
      raise AiWorkspace::Errors::Unauthorized unless @room.reload.accessible_to?(current_user)
      AiWorkspace::PersonalEnablement.authorize!(actor: current_user)
    end
    spend_review = if mode == "beautify"
      { prepared_review_token: AiWorkspace::PreparedSpendReview.issue_own_draft!(
        actor: current_user, room: @room, prepared: plan.prepared,
        request_id: request.request_id, personal_revision: personal_revision),
        prepared_request_id: request.request_id }
    elsif request.goal_source == "room_instructions"
      # Only the executable Answer contract receives a spend review; legacy
      # personal-goal previews remain read-only and cannot dispatch Answer.
      { prepared_review_token: AiWorkspace::PreparedSpendReview.issue_answer!(
        actor: current_user, room: @room, compiled: compiled,
        request_id: request.request_id, personal_revision: personal_revision),
        prepared_request_id: request.request_id }
    else
      {}
    end
    render json: {
      mode: compiled.mode, contract_version: compiled.version,
      source_token: source_token,
      effective_plan: effective,
      fingerprint: compiled.fingerprint,
      source_ids: compiled.source_ids, goal_revision: compiled.goal_revision,
      goal_purpose: plan.goal_snapshot&.fetch(:purpose),
      sources: (mode == "answer" ? plan.prepared.rows.map { |row|
        { ref: "M#{row.message_id}", speaker: row.speaker, text: row.text }
          .merge(AiWorkspace::ContextTextPacking.metadata(row))
      } : []),
      draft_preview: (mode == "beautify" ? plan.prepared.rows.first.text : nil),
      provider_called: false, budget_reserved: false,
      message_sent: false, automatic_send_active: false
    }.merge(compiled.knowledge_ids ? {
      knowledge_ids: compiled.knowledge_ids, knowledge_sources: payload.fetch("knowledge_sources")
    } : {}).merge(spend_review)
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::Errors::ConsentRequired
    render json: { error: "context_consent_required" }, status: :unprocessable_entity
  rescue AiWorkspace::Errors::ContextCapacityExceeded
    # A bounded, preview-only reason; never return rejected source data,
    # counts, revisions or a review receipt from this path.
    render json: { error: "context_capacity_exceeded" }, status: :unprocessable_entity
  rescue AiWorkspace::Errors::InvalidSelection,
    AiWorkspace::Errors::InvalidPreset,
    AiWorkspace::Providers::XaiResponses::ProviderUnavailable
    render json: { error: "invalid_or_stale_input" }, status: :unprocessable_entity
  end

  private

  def render_contextual_preview(request, knowledge_ids: nil, selected_ids: nil, instruction_revision: nil)
    plan = AiWorkspace::GenerationOrchestrator.new.prepare(request: request)
    service = AiWorkspace::ContextualDraftPreflight.new
    snapshot = service.prepare(actor: current_user, room: @room, prepared: plan.prepared,
      knowledge_ids: knowledge_ids, selected_ids: selected_ids, instruction_revision: instruction_revision)
    bundle = snapshot.bundle
    token = snapshot.input ? service.issue_token(snapshot: snapshot, actor: current_user, room: @room) : nil
    service.revalidate!(snapshot: snapshot, actor: current_user, room: @room, prepared: plan.prepared)
    spend_review = if token
      { prepared_review_token: AiWorkspace::PreparedSpendReview.issue_contextual_draft!(
        actor: current_user, room: @room, prepared: plan.prepared, snapshot: snapshot,
        request_id: request.request_id, personal_revision: snapshot.personal_revision),
        prepared_request_id: request.request_id }
    else
      {}
    end
    service.revalidate!(snapshot: snapshot, actor: current_user, room: @room, prepared: plan.prepared)
    transport = if token
      AiWorkspace::Providers::XaiResponses.compile_contextual_draft(plan.prepared,
        bundle: bundle, room_id: @room.id, actor_id: current_user.id, knowledge: snapshot.knowledge,
        room_instruction: snapshot.room_instruction)
    end
    render json: {
      mode: "beautify", context_token: token,
      context_status: token ? "ready" : "no_relevant_context",
      source_ids: bundle.source_ids,
      sources: bundle.rows.map { |row|
        { ref: "M#{row.message_id}", speaker: row.speaker, text: row.text }
          .merge(AiWorkspace::ContextTextPacking.metadata(row))
      },
      draft_preview: plan.prepared.rows.first.text,
      effective_plan: { schema_version: 1,
        task: (JSON.parse(snapshot.input.fetch(:user_content)).fetch("task") if transport),
        one_shot_options: { preset_id: plan.prepared.preset_snapshot.fetch("id"),
          writing_language: plan.prepared.writing_language, writing_tone: plan.prepared.writing_tone },
        provider_request: (transport.slice(:model, :request_metadata) if transport),
        context: { policy: "draft_reference_context",
        scanned: bundle.scanned_messages, included: bundle.rows.size,
        max_messages: AiWorkspace::ReplyContextBuilder::MAX_MESSAGES,
        max_context_chars: AiWorkspace::ReplyContextBuilder::MAX_CONTEXT_CHARS,
        full_history_covered: false,
        capacity: (AiWorkspace::KnowledgeInputV1.capacity(history: bundle,
          knowledge_rows: JSON.parse(snapshot.input.fetch(:user_content)).fetch("knowledge_sources", [])) if transport) },
        request_envelope: transport&.fetch(:request_envelope),
        provider_called: false, budget_reserved: false,
        on_paid_request_reservation_usd: "0.100000", separate_manual_send_required: true },
      provider_called: false, budget_reserved: false, message_sent: false,
      automatic_send_active: false
    }.merge(snapshot.room_instruction ? { room_instruction: snapshot.room_instruction.public_snapshot } : {})
      .merge(snapshot.selected_ids ? { selected_ids: snapshot.selected_ids } : {})
      .merge(snapshot.knowledge ? {
      knowledge_ids: snapshot.knowledge.receipt.fetch("ids"),
      knowledge_sources: JSON.parse(snapshot.input.fetch(:user_content)).fetch("knowledge_sources"),
      knowledge_limits: { combined_max_characters: AiWorkspace::ReplyContextBuilder::MAX_CONTEXT_CHARS,
        combined_max_sources: AiWorkspace::ReplyContextBuilder::MAX_MESSAGES }
    } : {}).merge(spend_review)
  end

  def load_authorized_room!
    @room = Room.find_by(id: params[:room_id])
    return head :not_found unless @room
    return head :forbidden unless @room.accessible_to?(current_user)
    unless @room.is_private?
      raw = params[:preview]
      return head :forbidden unless raw.is_a?(ActionController::Parameters) &&
        raw[:mode] == "beautify" && raw[:working_copy] == true &&
        !raw.key?(:contextual)
    end

    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
  end

  def limit_previews
    enforce_request_limit(scope: "ai-generation-input-preview", limit: 12,
      period: 60.seconds)
  end
end
