# frozen_string_literal: true

# Synthetic configuration only. Routes are absent outside Rails test.
# Do not use this endpoint as production enablement or a worker capability.
class RoomAiDialogueConfigurationsController < ApplicationController
  wrap_parameters false
  before_action :private_response
  before_action :authenticate_user!
  before_action :load_room!
  before_action :limit_writes, only: %i[update decide review_dependencies simulate control]
  before_action :limit_reads, only: %i[history simulation_inputs control_state]

  def show
    configuration = AiWorkspace::DialogueOfflineConfiguration.new
    result = if params[:view] == "editor"
      configuration.read_editor(actor: current_user, room: @room)
    else
      configuration.read(actor: current_user, room: @room)
    end
    render json: result
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::Errors::InvalidSelection
    head :unprocessable_entity
  end

  def control_state
    render json: AiWorkspace::DialogueOfflineConfiguration.new.read_control(actor: current_user, room: @room)
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::Errors::InvalidSelection
    head :unprocessable_entity
  end

  def control
    return head :unsupported_media_type unless request.media_type == "application/json"
    return head :payload_too_large if request.raw_post.bytesize > 48_000
    body = request.request_parameters
    raw = body["automation"]
    return head :unprocessable_entity unless body.keys == ["automation"] && raw.is_a?(Hash)
    render json: AiWorkspace::DialogueOfflineConfiguration.new.control!(
      actor: current_user, room: @room, payload: raw.to_hash)
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::DialoguePolicyStore::Conflict, AiWorkspace::DialogueSimulationJournal::Conflict
    render json: {error: "stale_control_state"}, status: :conflict
  rescue AiWorkspace::Errors::ConsentRequired, AiWorkspace::Errors::InvalidSelection, ActiveRecord::RecordInvalid
    head :unprocessable_entity
  end

  def history
    render json: AiWorkspace::DialogueOfflineConfiguration.new.read_history(actor: current_user, room: @room,
      after_revision: cursor!(:after_revision, 10), after_event_id: cursor!(:after_event_id, 19),
      after_run_id: cursor!(:after_run_id, 19))
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::Errors::InvalidSelection
    head :unprocessable_entity
  end

  def simulation_inputs
    render json: AiWorkspace::DialogueOfflineConfiguration.new.simulation_inputs(actor: current_user, room: @room)
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::Errors::InvalidSelection
    head :unprocessable_entity
  end

  def simulate
    return head :unsupported_media_type unless request.media_type == "application/json"
    return head :payload_too_large if request.raw_post.bytesize > 4_000
    body = request.request_parameters
    raw = body["automation"]
    return head :unprocessable_entity unless body.keys == ["automation"] && raw.is_a?(Hash)
    render json: AiWorkspace::DialogueOfflineConfiguration.new.simulate(
      actor: current_user, room: @room, payload: raw.to_hash)
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::DialoguePolicyStore::Conflict
    render json: {error: "stale_simulation_inputs"}, status: :conflict
  rescue AiWorkspace::DialoguePolicyStore::SourceExpired
    render json: {error: "event_expired"}, status: :unprocessable_entity
  rescue AiWorkspace::Errors::ConsentRequired, AiWorkspace::Errors::InvalidSelection
    head :unprocessable_entity
  end

  def review_dependencies
    return head :unsupported_media_type unless request.media_type == "application/json"
    return head :payload_too_large if request.raw_post.bytesize > 4_000
    body = request.request_parameters
    raw = body["automation"]
    return head :unprocessable_entity unless body.keys == ["automation"] && raw.is_a?(Hash)
    render json: AiWorkspace::DialogueOfflineConfiguration.new.review_dependencies(
      actor: current_user, room: @room, payload: raw.to_hash)
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::DialoguePolicyStore::Conflict
    render json: {error: "stale_revision"}, status: :conflict
  rescue AiWorkspace::Errors::ConsentRequired
    render json: {error: "prerequisite_consent_required"}, status: :unprocessable_entity
  rescue AiWorkspace::Errors::InvalidSelection
    head :unprocessable_entity
  end

  def update
    return head :unsupported_media_type unless request.media_type == "application/json"
    return head :payload_too_large if request.raw_post.bytesize > 48_000
    body = request.request_parameters
    raw = body["automation"]
    return head :unprocessable_entity unless body.keys == ["automation"] && raw.is_a?(Hash)
    render json: AiWorkspace::DialogueOfflineConfiguration.new.publish!(
      actor: current_user, room: @room, payload: raw.to_hash)
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::DialoguePolicyStore::Conflict
    render json: {error: "stale_revision"}, status: :conflict
  rescue AiWorkspace::Errors::ConsentRequired
    render json: {error: "prerequisite_consent_required"}, status: :unprocessable_entity
  rescue AiWorkspace::Errors::InvalidSelection, ActiveRecord::RecordInvalid
    head :unprocessable_entity
  end

  def review
    render json: AiWorkspace::DialogueOfflineConfiguration.new.review(actor: current_user, room: @room)
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::Errors::InvalidSelection
    head :unprocessable_entity
  end

  def decide
    return head :unsupported_media_type unless request.media_type == "application/json"
    return head :payload_too_large if request.raw_post.bytesize > 2_000
    body = request.request_parameters
    raw = body["consent"]
    return head :unprocessable_entity unless body.keys == ["consent"] && raw.is_a?(Hash)
    render json: AiWorkspace::DialogueOfflineConfiguration.new.decide!(
      actor: current_user, room: @room, payload: raw.to_hash)
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  rescue AiWorkspace::DialoguePolicyStore::Conflict
    render json: {error: "stale_revision_or_decision"}, status: :conflict
  rescue AiWorkspace::Errors::ConsentRequired
    render json: {error: "prerequisite_consent_required"}, status: :unprocessable_entity
  rescue AiWorkspace::Errors::InvalidSelection, ActiveRecord::RecordInvalid
    head :unprocessable_entity
  end

  private

  def private_response
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
  end

  def load_room!
    return head :not_found unless Rails.env.test?
    @room = Room.find_by(id: params[:room_id])
    return head :not_found unless @room
    return head :forbidden unless @room.direct_message? && @room.accessible_to?(current_user)
  end

  def cursor!(key, digits)
    raw = params[key]
    return 0 if raw.nil?
    unless raw.is_a?(String) && raw.match?(/\A(?:0|[1-9][0-9]{0,18})\z/) && raw.length <= digits
      raise AiWorkspace::Errors::InvalidSelection
    end
    raw.to_i
  end

  def limit_reads
    enforce_request_limit(scope: "offline-dialogue-observation", limit: 30, period: 60.seconds)
  end

  def limit_writes
    enforce_request_limit(scope: "offline-dialogue-configuration", limit: 12, period: 60.seconds)
  end
end
