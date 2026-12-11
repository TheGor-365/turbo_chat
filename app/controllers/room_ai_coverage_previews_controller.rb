# frozen_string_literal: true

# FCC-2b: on-demand inventory only; never calls a model or reserves budget.
# The endpoint is intentionally separate from the nine-excerpt Grok preview.
class RoomAiCoveragePreviewsController < ApplicationController
  before_action :authenticate_user!
  before_action :limit_coverage_preview, only: :show
  before_action :limit_message_preview, only: :message
  before_action :limit_summary_preview, only: :summary

  def show
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"

    room = Room.find_by(id: params[:room_id])
    return head :not_found unless room
    return head :forbidden unless room.is_private? && room.accessible_to?(current_user)

    preview = AiWorkspace::ConversationCoveragePreviewV1.new(snapshot: independent_snapshot).call(
      room: room, actor: current_user,
      page: params[:page], page_size: params[:page_size], token: params[:token]
    )
    render json: preview
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::Errors::ConsentRequired, AiWorkspace::Errors::InvalidSelection
    # Never echo submitted tokens, private sources, missing grants or
    # former-member identities in an error response.
    render json: { error: "Coverage preview unavailable or changed." },
      status: :unprocessable_entity
  end

  # One explicitly clicked source. Do not accept arbitrary historical text:
  # the service re-runs the room's consent-scoped coverage and DLP gates.
  def message
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"

    room = Room.find_by(id: params[:room_id])
    return head :not_found unless room
    return head :forbidden unless room.is_private? && room.accessible_to?(current_user)

    payload = AiWorkspace::ConversationCoverageMessageV1.new(snapshot: independent_snapshot).call(
      room: room, actor: current_user, message_id: params[:message_id]
    )
    render json: payload
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::Errors::ConsentRequired, AiWorkspace::Errors::InvalidSelection
    render json: { error: "Message preview unavailable or changed." },
      status: :unprocessable_entity
  end

  # Explicit local review only. Use a filtered POST body rather than a
  # query string; the summary review token has its own signing namespace.
  def summary
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"

    room = Room.find_by(id: params[:room_id])
    return head :not_found unless room
    return head :forbidden unless room.is_private? && room.accessible_to?(current_user)

    raw = params[:preview]
    unless raw.is_a?(ActionController::Parameters) &&
        (raw.keys - %w[page query token]).empty?
      raise AiWorkspace::Errors::InvalidSelection, "Invalid summary preview."
    end
    page = raw.fetch(:page, 1)
    query = raw.fetch(:query, "")
    token = raw[:token]
    unless page.instance_of?(Integer) && query.instance_of?(String) &&
        (!raw.key?(:token) || token.instance_of?(String))
      raise AiWorkspace::Errors::InvalidSelection, "Invalid summary preview."
    end
    payload = AiWorkspace::ConversationExtractiveSummaryV1.new(snapshot: independent_snapshot).call(
      room: room, actor: current_user, page: page, query: query, token: token)
    ids = payload.fetch(:sources).map { |row| row.fetch(:id) }
    links = ids.empty? ? {} : AiWorkspace::SourceLinks.for_authorized_room!(
      room: room, actor: current_user, ids: ids)
    render json: payload.merge(sources: payload.fetch(:sources).map { |row|
      row.merge(url: links.fetch(row.fetch(:id)))
    })
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::Errors::ConsentRequired, AiWorkspace::Errors::InvalidSelection
    render json: { error: "Summary preview unavailable or changed." },
      status: :unprocessable_entity
  end

  private

  def independent_snapshot
    AiWorkspace::ConversationCoverageSnapshotV2.new(
      access: AiWorkspace::RoomContextAccess::Independent.new)
  end

  def limit_summary_preview
    enforce_request_limit(scope: "ai-coverage-summary-preview", limit: 8, period: 60.seconds)
  end

  def limit_message_preview
    enforce_request_limit(scope: "ai-coverage-message-preview", limit: 15, period: 60.seconds)
  end

  def limit_coverage_preview
    enforce_request_limit(scope: "ai-coverage-preview", limit: 8, period: 60.seconds)
  end
end
