# frozen_string_literal: true

class RoomAiDraftsController < ApplicationController
  before_action :authenticate_user!
  before_action :limit_generation

  def create
    AiWorkspace::ProductionPilot.authorize!(actor: current_user)
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    return render(json: { error: "AI generation disabled." }, status: :service_unavailable) unless
      AiWorkspace::ManualDraftGeneration.enabled?

    room = Room.find_by(id: params[:room_id])
    return head :not_found unless room
    return head :forbidden unless room.accessible_to?(current_user)
    envelope = params.require(:draft)
    raise AiWorkspace::Errors::InvalidSelection unless envelope.is_a?(ActionController::Parameters)
    if envelope.key?(:context_token) &&
        (!envelope[:context_token].is_a?(String) || envelope[:context_token].blank?)
      raise AiWorkspace::Errors::InvalidSelection, "Invalid context preview token."
    end
    if envelope.key?(:instruction_revision)
      raise AiWorkspace::Errors::InvalidSelection unless envelope.key?(:context_token) &&
        envelope[:instruction_revision].instance_of?(Integer) && envelope[:instruction_revision].between?(1, 1_000_000_000)
    end
    if envelope.key?(:selected_ids)
      raise AiWorkspace::Errors::InvalidSelection unless envelope.key?(:context_token) &&
        AiWorkspace::KnowledgeAssets.valid_ids?(envelope[:selected_ids])
    end
    if envelope.key?(:knowledge_ids)
      raise AiWorkspace::Errors::InvalidSelection unless envelope.key?(:context_token) &&
        AiWorkspace::KnowledgeAssets.valid_ids?(envelope[:knowledge_ids])
    end
    unless envelope[:prepared_review_token].is_a?(String) &&
        envelope[:prepared_review_token].bytesize.between?(1, AiWorkspace::PreparedSpendReview::MAX_TOKEN_BYTES) &&
        envelope[:prepared_review_token].present?
      raise AiWorkspace::Errors::InvalidSelection, "Invalid prepared review token."
    end
    draft = envelope.permit(:text, :preset_id, :consent, :request_id, :target_locale, :writing_language, :writing_tone, :context_token, :prepared_review_token)
    context_snapshot = nil
    if draft.key?(:context_token)
      raise AiWorkspace::Errors::ProviderUnavailable unless AiWorkspace::ManualDraftGeneration.contextual_enabled?
      prepared = AiWorkspace::OwnDraftPreflight.new.prepare(
        actor: current_user, room: room, draft_text: draft[:text],
        preset_id: draft[:preset_id], target_locale: draft[:target_locale],
        writing_language: draft[:writing_language], writing_tone: draft[:writing_tone],
        approved_preview: true)
      context_snapshot = AiWorkspace::ContextualDraftPreflight.new.verify_token!(
        token: draft[:context_token], actor: current_user, room: room, prepared: prepared,
        knowledge_ids: envelope[:knowledge_ids], selected_ids: envelope[:selected_ids],
        instruction_revision: envelope[:instruction_revision])
    end
    result = AiWorkspace::ManualDraftGeneration.new.call(
      actor: current_user, room: room, draft_text: draft[:text],
      preset_id: draft[:preset_id], request_id: draft[:request_id],
      confirmed: draft[:consent], target_locale: draft[:target_locale],
      writing_language: draft[:writing_language], writing_tone: draft[:writing_tone],
      context_snapshot: context_snapshot,
      prepared_review_token: draft[:prepared_review_token]
    )
    unchanged = result.text == draft[:text]
    receipt = result.context_receipt
    raise AiWorkspace::Errors::InvalidSelection if context_snapshot && !receipt
    render json: { text: result.text, model: result.model,
      outcome: unchanged ? "unchanged" : "changed",
      source_ids: result.source_ids || [],
      generation_details: result.generation_details,
      cost_usd: format("%.6f", result.cost_ticks / 10_000_000_000.0),
      provenance_token: unchanged ? nil : AiWorkspace::DraftProvenance.issue(
        actor: current_user, room: room, source_text: result.text, draft_context: receipt,
        workflow: receipt ? "contextual_draft_edit" : "own_draft_edit"
      ) }
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::Errors::BudgetExceeded
    render json: { error: "AI request budget unavailable or exhausted." }, status: :too_many_requests
  rescue AiWorkspace::Errors::ConsentRequired
    render json: { error: "Explicit consent required." }, status: :unprocessable_entity
  rescue AiWorkspace::Errors::InvalidPreset, AiWorkspace::Errors::InvalidSelection,
    ActionController::ParameterMissing
    render json: { error: "Invalid draft or preset." }, status: :unprocessable_entity
  rescue AiWorkspace::Errors::ProviderUnavailable
    render json: { error: "AI provider unavailable. Draft unchanged." }, status: :service_unavailable
  end

  private

  def limit_generation
    enforce_request_limit(scope: "ai-manual-generation", limit: 2, period: 60.seconds)
  end
end
