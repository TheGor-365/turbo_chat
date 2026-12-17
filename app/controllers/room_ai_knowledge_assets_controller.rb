# frozen_string_literal: true

# Explicit room text management. No generation, provider, ledger or Send.
class RoomAiKnowledgeAssetsController < ApplicationController
  before_action :no_store
  before_action :authenticate_user!
  before_action :load_room!
  before_action :limit_reads, only: %i[index show]
  before_action :limit_writes, only: %i[create update share revoke destroy]

  rescue_from AiWorkspace::Errors::Unauthorized do
    head :forbidden
  end
  rescue_from AiWorkspace::Errors::ConsentRequired, AiWorkspace::Errors::InvalidSelection,
    ActiveRecord::RecordInvalid do
    render json: { error: "invalid_or_stale_knowledge" }, status: :unprocessable_entity
  end
  rescue_from ActiveRecord::StaleObjectError, ActiveRecord::RecordNotFound do
    render json: { error: "invalid_or_stale_knowledge" }, status: :conflict
  end

  def index
    cursor = params[:after_id]
    if !cursor.nil? && (!(cursor.instance_of?(String) || cursor.instance_of?(Integer)) ||
        !cursor.to_s.match?(/\A[1-9]\d{0,17}\z/))
      return head :unprocessable_entity
    end
    render json: inventory.list!(room: @room, actor: current_user, after_id: cursor&.to_i)
  end

  def show
    render json: inventory.show!(room: @room, actor: current_user, id: asset_id!)
  end

  def create
    raw = input!(%w[text])
    asset = service.create!(room: @room, actor: current_user, text: text!(raw))
    render json: inventory.show!(room: @room, actor: current_user, id: asset.id), status: :created
  end

  def update
    raw = input!(%w[expected_revision text])
    service.edit!(room: @room, actor: current_user, id: asset_id!,
      expected_revision: revision!(raw), text: text!(raw))
    render_current
  end

  def share
    raw = input!(%w[confirmed expected_revision])
    # Separate affirmative action, not an implicit consequence of editing.
    service.share!(room: @room, actor: current_user, id: asset_id!,
      expected_revision: revision!(raw), confirmed: raw[:confirmed])
    render_current
  end

  def revoke
    raw = input!(%w[expected_revision])
    service.revoke!(room: @room, actor: current_user, id: asset_id!,
      expected_revision: revision!(raw))
    render_current
  end

  def destroy
    raw = input!(%w[expected_revision])
    service.delete!(room: @room, actor: current_user, id: asset_id!, expected_revision: revision!(raw))
    head :no_content
  end

  private

  def load_room!
    # Local management/revoke must remain available even if personal AI is OFF.
    # Production pilot controls provider use, not deletion of owner's text.
    @room = Room.find_by(id: params[:room_id])
    return head :not_found unless @room
    return head :forbidden unless @room.is_private? && @room.accessible_to?(current_user)
    return head :service_unavailable unless AiKnowledgeAsset.table_exists?
  end

  def no_store
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
  end

  def input!(keys)
    raw = params[:knowledge]
    unless raw.is_a?(ActionController::Parameters) && raw.keys.sort == keys.sort
      raise AiWorkspace::Errors::InvalidSelection
    end
    raw
  end

  def text!(raw)
    value = raw[:text]
    unless value.instance_of?(String) && value.valid_encoding? &&
        value.bytesize.between?(1, AiKnowledgeAsset::MAX_BYTES)
      raise AiWorkspace::Errors::InvalidSelection
    end
    value
  end

  def revision!(raw)
    value = raw[:expected_revision]
    raise AiWorkspace::Errors::InvalidSelection unless value.instance_of?(Integer) && value >= 0
    value
  end

  def asset_id!
    id = params[:id]
    raise AiWorkspace::Errors::InvalidSelection unless id.is_a?(String) && id.match?(/\A[1-9]\d{0,17}\z/)
    id.to_i
  end

  def inventory
    @inventory ||= AiWorkspace::KnowledgeInventory.new
  end

  def service
    @service ||= AiWorkspace::KnowledgeAssets.new
  end

  def render_current
    render json: inventory.show!(room: @room, actor: current_user, id: asset_id!)
  end

  def limit_reads
    enforce_request_limit(scope: "room-ai-knowledge-read", limit: 30, period: 60.seconds)
  end

  def limit_writes
    enforce_request_limit(scope: "room-ai-knowledge-write", limit: 20, period: 60.seconds)
  end
end
