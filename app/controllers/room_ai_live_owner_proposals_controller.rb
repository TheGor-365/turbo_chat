# frozen_string_literal: true

# Owner-only read surface for durable live FAQ proposals. It never approves,
# writes a chat message, schedules work, invokes a provider or sends.
class RoomAiLiveOwnerProposalsController < ApplicationController
  wrap_parameters false
  before_action :no_store
  before_action :authenticate_user!
  before_action :load_room!
  before_action :limit_reads, only: :index
  before_action :limit_writes, only: :review

  rescue_from AiWorkspace::Errors::Unauthorized do
    head :forbidden
  end
  rescue_from AiWorkspace::DialogueLiveOwnerProposalInbox::Unavailable do
    head :service_unavailable
  end
  rescue_from AiWorkspace::DialogueLiveOwnerProposalInbox::Conflict do
    render json: {error: "proposal_already_reviewed"}, status: :conflict
  end
  rescue_from AiWorkspace::Errors::InvalidSelection, ActiveRecord::RecordInvalid do
    head :unprocessable_entity
  end

  def index
    render json: {items: inbox.list!(actor: current_user, room: @room)}
  end

  def review
    raw = review_payload!
    return if performed?
    item = inbox.decide!(actor: current_user, room: @room, proposal_id: proposal_id!,
      decision: raw.fetch("decision"), expected_status: raw.fetch("expected_status"))
    status = item.fetch(:status) == "stale" ? :conflict : :ok
    render json: {item: item}, status: status
  end

  private

  def review_payload!
    return head :unsupported_media_type unless request.media_type == "application/json"
    return head :payload_too_large if request.raw_post.bytesize > 12_000
    body = request.request_parameters
    raw = body["proposal"]
    valid = body.keys == ["proposal"] && raw.is_a?(Hash) &&
      raw.keys.sort == %w[confirmed decision expected_status] && raw["confirmed"] == true &&
      %w[accept reject].include?(raw["decision"]) && raw["expected_status"] == "pending"
    raise AiWorkspace::Errors::InvalidSelection unless valid
    raw
  end

  def proposal_id!
    id = params[:id]
    raise AiWorkspace::Errors::InvalidSelection unless id.is_a?(String) && id.match?(/\A[1-9]\d{0,17}\z/)
    id.to_i
  end

  def limit_writes
    enforce_request_limit(scope: "room-ai-live-owner-proposals-review", limit: 12, period: 60.seconds)
  end

  def load_room!
    @room = Room.find_by(id: params[:room_id])
    return head :not_found unless @room
    return head :forbidden unless @room.direct_message? && @room.accessible_to?(current_user)
  end

  def no_store
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
  end

  def limit_reads
    enforce_request_limit(scope: "room-ai-live-owner-proposals", limit: 20, period: 60.seconds)
  end

  def inbox
    @inbox ||= AiWorkspace::DialogueLiveOwnerProposalInbox.new
  end
end
