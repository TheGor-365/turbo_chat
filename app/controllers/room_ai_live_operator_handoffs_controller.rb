# frozen_string_literal: true

# Owner-only inbox for bounded live handoffs. Acknowledgement is not Send.
class RoomAiLiveOperatorHandoffsController < ApplicationController
  wrap_parameters false
  before_action :no_store
  before_action :authenticate_user!
  before_action :load_room!
  before_action :limit_reads, only: :index
  before_action :limit_writes, only: [:acknowledge, :close]

  rescue_from AiWorkspace::Errors::Unauthorized do
    head :forbidden
  end
  rescue_from AiWorkspace::DialogueLiveOperatorHandoffInbox::Unavailable do
    head :service_unavailable
  end
  rescue_from AiWorkspace::DialogueLiveOperatorHandoffInbox::Conflict do
    render json: {error: action_name == "close" ? "handoff_no_longer_open" : "handoff_already_acknowledged"},
      status: :conflict
  end
  rescue_from AiWorkspace::Errors::InvalidSelection, ActiveRecord::RecordInvalid do
    head :unprocessable_content
  end

  def index
    render json: {items: inbox.list!(actor: current_user, room: @room)}
  end

  def acknowledge
    raw = handoff_payload!(%w[pending])
    return if performed?
    item = inbox.acknowledge!(actor: current_user, room: @room,
      handoff_id: handoff_id!, expected_status: raw.fetch("expected_status"))
    render json: {item: item}, status: item.fetch(:status) == "stale" ? :conflict : :ok
  end

  def close
    raw = handoff_payload!(%w[pending acknowledged])
    return if performed?
    item = inbox.close!(actor: current_user, room: @room, handoff_id: handoff_id!,
      expected_status: raw.fetch("expected_status"), confirmed: raw.fetch("confirmed"))
    render json: {item: item}
  end

  private

  def handoff_payload!(statuses)
    return head :unsupported_media_type unless request.media_type == "application/json"
    return head :payload_too_large if request.raw_post.bytesize > 8_000
    body = request.request_parameters
    raw = body["handoff"]
    valid = body.keys == ["handoff"] && raw.is_a?(Hash) &&
      raw.keys.sort == %w[confirmed expected_status] && raw["confirmed"] == true &&
      statuses.include?(raw["expected_status"])
    raise AiWorkspace::Errors::InvalidSelection unless valid
    raw
  end

  def handoff_id!
    id = params[:id]
    raise AiWorkspace::Errors::InvalidSelection unless id.is_a?(String) && id.match?(/\A[1-9]\d{0,17}\z/)
    id.to_i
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
    enforce_request_limit(scope: "room-ai-live-owner-handoffs", limit: 20, period: 60.seconds)
  end

  def limit_writes
    enforce_request_limit(scope: "room-ai-live-owner-handoffs-ack", limit: 12, period: 60.seconds)
  end

  def inbox
    @inbox ||= AiWorkspace::DialogueLiveOperatorHandoffInbox.new
  end
end
