# frozen_string_literal: true

# Owner-only read surface for durable live FAQ proposals. It never approves,
# writes a chat message, schedules work, invokes a provider or sends.
class RoomAiLiveOwnerProposalsController < ApplicationController
  before_action :no_store
  before_action :authenticate_user!
  before_action :load_room!
  before_action :limit_reads

  rescue_from AiWorkspace::Errors::Unauthorized do
    head :forbidden
  end
  rescue_from AiWorkspace::DialogueLiveOwnerProposalInbox::Unavailable do
    head :service_unavailable
  end

  def index
    render json: {items: inbox.list!(actor: current_user, room: @room)}
  end

  private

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
