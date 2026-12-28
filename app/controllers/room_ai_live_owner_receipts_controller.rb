# frozen_string_literal: true

# Owner-only projection of committed live replies and their durable receipts.
# Acknowledgement records owner awareness only, never recipient delivery.
class RoomAiLiveOwnerReceiptsController < ApplicationController
  wrap_parameters false
  before_action :no_store
  before_action :authenticate_user!
  before_action :load_room!
  before_action :limit_reads, only: :index
  before_action :limit_writes, only: :acknowledge

  rescue_from AiWorkspace::Errors::Unauthorized do
    head :forbidden
  end
  rescue_from AiWorkspace::DialogueSimulationJournal::Conflict do
    render json: {error: "receipt_already_acknowledged"}, status: :conflict
  end
  rescue_from AiWorkspace::Errors::InvalidSelection, ActiveRecord::RecordInvalid do
    head :unprocessable_content
  end

  def index
    render json: inbox.read_live(actor: current_user, room: @room,
      after_event_id: cursor!, limit: limit!)
  end

  def acknowledge
    raw = acknowledgement_payload!
    return if performed?
    entry = inbox.acknowledge_live!(actor: current_user, room: @room,
      event_id: event_id!, expected_status: raw.fetch("expected_status"),
      confirmed: raw.fetch("confirmed"))
    render json: {entry: entry}
  end

  private

  def cursor!
    raw = params[:after_event_id]
    return 0 if raw.nil? || raw == ""
    raise AiWorkspace::Errors::InvalidSelection unless raw.is_a?(String) &&
      raw.match?(/\A(?:0|[1-9]\d{0,18})\z/)
    raw.to_i
  end

  def limit!
    raw = params[:limit]
    return AiWorkspace::DialogueOwnerNotificationInbox::DEFAULT_PAGE if raw.nil?
    raise AiWorkspace::Errors::InvalidSelection unless raw.is_a?(String) && raw.match?(/\A(?:[1-9]|1\d|20)\z/)
    raw.to_i
  end

  def acknowledgement_payload!
    return head :unsupported_media_type unless request.media_type == "application/json"
    return head :payload_too_large if request.raw_post.bytesize > 8_000
    body = request.request_parameters
    raw = body["receipt"]
    valid = body.keys == ["receipt"] && raw.is_a?(Hash) &&
      raw.keys.sort == %w[confirmed expected_status] &&
      raw["confirmed"] == true && raw["expected_status"] == "pending"
    raise AiWorkspace::Errors::InvalidSelection unless valid
    raw
  end

  def event_id!
    id = params[:event_id]
    raise AiWorkspace::Errors::InvalidSelection unless id.is_a?(String) && id.match?(/\A[1-9]\d{0,18}\z/)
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
    enforce_request_limit(scope: "room-ai-live-owner-receipts", limit: 20, period: 60.seconds)
  end

  def limit_writes
    enforce_request_limit(scope: "room-ai-live-owner-receipts-ack", limit: 12, period: 60.seconds)
  end

  def inbox
    @inbox ||= AiWorkspace::DialogueOwnerNotificationInbox.new
  end
end
