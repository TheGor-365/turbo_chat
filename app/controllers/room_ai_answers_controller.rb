# frozen_string_literal: true

# Manual, single-use answer generation; never auto-sends or creates messages.
class RoomAiAnswersController < ApplicationController
  before_action :authenticate_user!
  before_action :limit_requests

  def create
    AiWorkspace::ProductionPilot.authorize!(actor: current_user)
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    return render(json: { error: "ai_not_enabled" },
      status: :service_unavailable) unless AiWorkspace::AnswerGeneration.enabled?

    room = Room.find_by(id: params[:room_id])
    return head :not_found unless room
    return head :forbidden unless room.is_private? && room.accessible_to?(current_user)
    input = params[:answer]
    base = %w[confirmed draft_text expected_goal_revision goal_source request_id]
    allowed = base + %w[source_token selected_ids reply_target_id writing_overrides prepared_review_token knowledge_ids]
    return head :unprocessable_entity unless input.is_a?(ActionController::Parameters) &&
      (base - input.keys).empty? && (input.keys - allowed).empty?
    return head :unprocessable_entity unless input[:prepared_review_token].is_a?(String) &&
      input[:prepared_review_token].bytesize.between?(1, AiWorkspace::PreparedSpendReview::MAX_TOKEN_BYTES) &&
      input[:prepared_review_token].present?
    if input.key?(:knowledge_ids)
      return head :unprocessable_entity unless AiWorkspace::KnowledgeAssets.valid_ids?(input[:knowledge_ids])
    end
    selection = input.key?(:source_token) || input.key?(:selected_ids)
    return head :unprocessable_entity unless selection == input.key?(:reply_target_id)
    if selection
      return head :unprocessable_entity unless input[:source_token].is_a?(String) &&
        input[:source_token].bytesize.between?(1, AiWorkspace::SourceSelection::MAX_TOKEN_BYTES) &&
        input[:selected_ids].is_a?(Array) &&
        input[:selected_ids].length.between?(1, AiWorkspace::ReplyContextBuilder::MAX_MESSAGES) &&
        input[:selected_ids].all? { |id| id.instance_of?(Integer) && id.positive? } &&
        input[:selected_ids].uniq.length == input[:selected_ids].length
    end
    if input.key?(:reply_target_id)
      return head :unprocessable_entity unless input[:reply_target_id].instance_of?(Integer) &&
        input[:reply_target_id].positive?
    end
    return head :unprocessable_entity unless
      input[:confirmed] == "1" &&
      input[:goal_source] == "room_instructions" &&
      input[:draft_text].is_a?(String) && input[:draft_text].strip.empty? &&
      input[:expected_goal_revision].is_a?(Integer) &&
      input[:expected_goal_revision].between?(1, 1_000_000_000)

    delta = AiWorkspace::AnswerRequestPreferences.from_params!(input[:writing_overrides]) if input.key?(:writing_overrides)
    result = AiWorkspace::AnswerGeneration.new.call(actor: current_user, room: room,
      request_id: input[:request_id],
      expected_goal_revision: input[:expected_goal_revision],
      confirmed: input[:confirmed], draft_text: input[:draft_text],
      source_token: input[:source_token], selected_ids: input[:selected_ids],
      reply_target_id: input[:reply_target_id], writing_overrides: delta,
      prepared_review_token: input[:prepared_review_token], knowledge_ids: input[:knowledge_ids])
    render json: {
      mode: "answer", text: result.text, model: result.model,
      synthetic: result.synthetic == true,
      provider_called: result.synthetic != true,
      budget_reserved: result.synthetic != true,
      cost_usd: format("%.6f", result.cost_ticks / 10_000_000_000.0),
      source_ids: result.source_ids, goal_revision: result.goal_revision,
      generation_details: result.generation_details,
      provenance_token: AiWorkspace::DraftProvenance.issue(
        actor: current_user, room: room, source_text: result.text,
        workflow: result.synthetic == true ? "synthetic_answer" : "model_answer",
        answer_context: {
          "request_id" => result.request_id,
          "goal_revision" => result.goal_revision,
          "fingerprint" => result.fingerprint
        }.merge(selection ? {
          "source_token" => input[:source_token],
          "selected_ids" => input[:selected_ids],
          "reply_target_id" => input[:reply_target_id]
        } : {}).merge(delta ? { "writing_overrides" => delta } : {})
          .merge(input.key?(:knowledge_ids) ? { "knowledge_ids" => input[:knowledge_ids] } : {})),
      message_sent: false, automatic_send_active: false
    }
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::Errors::ConsentRequired
    render json: { error: "context_consent_required" }, status: :unprocessable_entity
  rescue AiWorkspace::Errors::InvalidSelection, AiWorkspace::Errors::InvalidPreset
    render json: { error: "invalid_or_stale_input" }, status: :unprocessable_entity
  rescue AiWorkspace::Errors::BudgetExceeded
    render json: { error: "budget_unavailable" }, status: :too_many_requests
  rescue AiWorkspace::Errors::ProviderUnavailable
    render json: { error: "provider_unavailable" }, status: :service_unavailable
  end

  private

  def limit_requests
    enforce_request_limit(scope: "ai-answer-generation", limit: 2,
      period: 60.seconds)
  end
end
