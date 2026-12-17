# frozen_string_literal: true

# Explicit local inspection of bounded context before a potential paid request.
# Unlike the provider endpoints, this never reserves budget or sends data out.
class RoomAiContextPreviewsController < ApplicationController
  before_action :authenticate_user!
  before_action :limit_preview

  def create
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    return head :service_unavailable unless AiWorkspace::ContextReplyGeneration.enabled?

    room = Room.find_by(id: params[:room_id])
    return head :not_found unless room
    return head :forbidden unless room.is_private? && room.accessible_to?(current_user)

    raw = params.require(:preview)
    return head :unprocessable_entity unless raw.is_a?(ActionController::Parameters)
    # Keep the existing discovery preview separate from executable review.
    # Merely opening the source picker must never arm a spend receipt.
    return render_prepared_review(room, raw) if raw.key?(:operation)

    details = raw.permit(:hint, :include_room_instructions)
    hint = details[:hint]
    choice = details[:include_room_instructions]
    raise AiWorkspace::Errors::InvalidSelection, "Invalid room-instruction choice." unless
      choice.nil? || %w[0 1].include?(choice)
    access = AiWorkspace::RoomContextAccess::Independent.new
    builder = AiWorkspace::ReplyContextBuilder.new(access: access)
    policy = AiWorkspace::ContextAuthorPolicy.new
    grant_revision = policy.fingerprint(room: room, actor: current_user)
    room_instruction = choice == "1" ? AiWorkspace::RoomInstructionContextV1.load!(
      room: room, actor: current_user) : nil
    bundle = builder.build(
      room: room, actor: current_user, hint: hint
    )
    # Re-evaluate membership/grants immediately before emitting bounded data.
    access.authorize!(room: room.reload, actor: current_user)
    links = AiWorkspace::SourceLinks.for_authorized_room!(room: room, actor: current_user, ids: bundle.source_ids)
    suggestion = AiWorkspace::SmartWorkflowV1.suggest(bundle: bundle, hint: hint)
    preset = AiWorkspace::BusinessPresetRegistryV1.for_task(suggestion.kind)
    business_plan = if preset
      recommended_ids = bundle.rows.reject { |row|
        bundle.selection_reasons.fetch(row.message_id) == "context_fallback"
      }.map(&:message_id)
      AiWorkspace::ContentTransformationV1.new(access: access).plan!(
        room: room, actor: current_user, bundle: bundle, task_kind: suggestion.kind,
        preset_key: preset.key, preset_version: preset.version,
        selected_source_ids: recommended_ids
      )
    end

    token = ActiveRecord::Base.uncached do
      fresh = builder.build(room: room.reload, actor: current_user, hint: hint)
      current_instruction = choice == "1" ? AiWorkspace::RoomInstructionContextV1.load!(
        room: room, actor: current_user) : nil
      unless fresh == bundle && current_instruction == room_instruction &&
          policy.fingerprint(room: room, actor: current_user) == grant_revision
        raise AiWorkspace::Errors::InvalidSelection, "Context changed during preview."
      end
      AiWorkspace::SourceSelection.issue(room: room, actor: current_user,
        bundle: bundle, hint: hint, room_instruction: room_instruction, access: access)
    end
    render json: {
      source_token: token,
      retrieval_version: bundle.retrieval_version,
      room_instruction: room_instruction&.public_snapshot,
      room_instruction_included: room_instruction.present?,
      scanned_messages: bundle.scanned_messages,
      # Derived only from consent-checked excerpts already present in bundle.
      smart_workflow: suggestion.to_h,
      business_plan: business_plan&.to_h,
      omitted_context_messages: bundle.omitted,
      disclaimer: "Lexical matches are not factual verification. Sources are recalculated when Generate is clicked.",
      sources: bundle.rows.map { |row|
        {
          id: row.message_id, speaker: row.speaker, text: row.text,
          truncated: row.truncated,
          reason: bundle.selection_reasons.fetch(row.message_id),
          url: links.fetch(row.message_id)
        }.merge(AiWorkspace::ContextTextPacking.metadata(row))
      }
    }
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::Errors::ConsentRequired, AiWorkspace::Errors::InvalidSelection,
    AiWorkspace::Errors::InvalidPreset,
    ActionController::ParameterMissing
    render json: { error: "Approved context or valid note unavailable." },
      status: :unprocessable_entity
  end

  private

  def render_prepared_review(room, raw)
    allowed = %w[operation kind hint source_token source_ids include_room_instructions]
    return head :unprocessable_entity unless raw.keys.all? { |key| allowed.include?(key) }
    operation = raw[:operation]
    return head :unprocessable_entity unless %w[reply task].include?(operation)
    kind = raw[:kind]
    if operation == "task"
      return head :unprocessable_entity unless kind.instance_of?(String)
      AiWorkspace::ConversationTaskV1.fetch!(kind)
      return head :service_unavailable unless AiWorkspace::ContextTaskGeneration.enabled?
    elsif raw.key?(:kind)
      return head :unprocessable_entity
    end
    if raw.key?(:hint)
      return head :unprocessable_entity unless raw[:hint].instance_of?(String)
    end
    if raw.key?(:include_room_instructions)
      return head :unprocessable_entity unless %w[0 1].include?(raw[:include_room_instructions])
    end
    if raw.key?(:source_token) || raw.key?(:source_ids)
      ids = raw[:source_ids]
      token = raw[:source_token]
      return head :unprocessable_entity unless token.is_a?(String) &&
        token.bytesize.between?(1, AiWorkspace::SourceSelection::MAX_TOKEN_BYTES) &&
        ids.is_a?(Array) && ids.size.between?(1, AiWorkspace::ReplyContextBuilder::MAX_MESSAGES) &&
        ids.all? { |id| id.instance_of?(Integer) && id.positive? } &&
        ids.uniq.size == ids.size
    end

    revision = AiWorkspace::PersonalEnablement.authorize!(actor: current_user).revision
    request_id = SecureRandom.uuid
    args = { actor: current_user, room: room, request_id: request_id,
      personal_revision: revision, kind: kind, hint: raw[:hint],
      source_token: raw[:source_token], selected_ids: raw[:source_ids],
      include_room_instructions: raw[:include_room_instructions],
      access: AiWorkspace::RoomContextAccess::Independent.new }
    review = AiWorkspace::PreparedSpendReview.issue_legacy_context!(**args)
    bundle = review.context.bundle
    links = AiWorkspace::SourceLinks.for_authorized_room!(room: room,
      actor: current_user, ids: bundle.source_ids)
    # Recheck the exact signed context after building source links, before
    # exposing any of its excerpts or compiled prompt to the browser.
    AiWorkspace::PreparedSpendReview.verify_legacy_context!(token: review.token, **args)
    render json: {
      operation: operation, kind: kind,
      provider_called: false, budget_reserved: false, message_sent: false, automatic_send_active: false,
      prepared_review_token: review.token, prepared_request_id: request_id,
      expires_in_seconds: AiWorkspace::PreparedSpendReview::TTL.to_i,
      purpose: kind.nil? ? "reply_proposal" : "conversation_outcome",
      reserved_ticks: AiWorkspace::PostgresUsageLedger::REQUEST_TICKS,
      model: review.context.transport.fetch(:model),
      provider_request: JSON.parse(review.context.transport.fetch(:body)),
      request_envelope: review.context.transport.fetch(:request_envelope),
      room_instruction: review.context.room_instruction&.public_snapshot,
      retrieval_version: bundle.retrieval_version,
      scanned_messages: bundle.scanned_messages,
      omitted_context_messages: bundle.omitted,
      sources: bundle.rows.map { |row|
        { id: row.message_id, speaker: row.speaker, text: row.text,
          truncated: row.truncated, reason: bundle.selection_reasons.fetch(row.message_id),
          url: links.fetch(row.message_id) }.merge(AiWorkspace::ContextTextPacking.metadata(row))
      },
      disclaimer: "Prepared locally; no provider, cost or Send. Review does not authorize inference."
    }
  end

  def limit_preview
    enforce_request_limit(scope: "ai-context-preview", limit: 12, period: 60.seconds)
  end
end
