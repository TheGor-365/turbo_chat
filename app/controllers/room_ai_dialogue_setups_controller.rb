# frozen_string_literal: true

# Configuration only. The reviewed pilot path cannot run a simulation,
# activate intake, spend or send. Production remains closed pending release.
class RoomAiDialogueSetupsController < ApplicationController
  wrap_parameters false
  PRESET_FIELDS = %w[expected_revision preset locale max_spend_ticks max_turns
    max_duration_seconds schedule use_instruction].freeze
  before_action :private_response
  before_action :require_setup_access
  before_action :authenticate_user!
  before_action :load_room!
  before_action :limit_reads, only: %i[show peer result]
  before_action :limit_writes, only: %i[review update decide discard_result]

  rescue_from AiWorkspace::Errors::Unauthorized do
    head :forbidden
  end
  rescue_from AiWorkspace::DialoguePolicyStore::Conflict do
    render json: {error: "stale_setup_review"}, status: :conflict
  end
  rescue_from AiWorkspace::Errors::ConsentRequired do
    render json: {error: "prerequisite_consent_required"}, status: :unprocessable_entity
  end
  rescue_from AiWorkspace::Errors::InvalidSelection, ActiveRecord::RecordInvalid do
    head :unprocessable_entity
  end
  # Rails resolves handlers from last declaration to first; the subclass
  # needs to be registered after its generic InvalidSelection parent.
  rescue_from AiWorkspace::Errors::ContextCapacityExceeded do
    render json: {error: "source_capacity_exceeded"}, status: :unprocessable_entity
  end

  rescue_from AiWorkspace::DialoguePolicyStore::SharedGoalRequired do
    render json: {error: "shared_goal_required"}, status: :unprocessable_entity
  end
  rescue_from AiWorkspace::DialoguePolicyStore::PersonalGoalRequired do
    render json: {error: "personal_goal_required"}, status: :unprocessable_entity
  end

  def show
    render json: {setup: store.read_product_setup(**actor_room),
      goal_prerequisite: store.observe_product_goal(**actor_room),
      readiness: AiWorkspace::DialogueRoomAutomationSummary.new.observe_product_readiness(**actor_room)}
  end

  def review
    raw = json_payload("automation")
    return if performed?
    selection = selection!(raw, PRESET_FIELDS)
    review = if pilot_request?
      store.review_pilot_preset!(**actor_room, **selection)
    else
      store.review_product_preset!(**actor_room, **selection)
    end
    render json: review
  end

  def update
    raw = json_payload("automation")
    return if performed?
    if pilot_request?
      selection = selection!(raw, PRESET_FIELDS + %w[confirmed review_token])
      applied = store.apply_pilot_preset!(**actor_room, **selection)
    elsif raw["mode"] == "off"
      raise AiWorkspace::Errors::InvalidSelection unless raw.keys.sort == %w[confirmed expected_revision mode] &&
        raw["confirmed"] == true && raw["expected_revision"].instance_of?(Integer) &&
        raw["expected_revision"].between?(1, 2_147_483_646)
      applied = store.publish_product_setup!(**actor_room, expected_revision: raw["expected_revision"],
        confirmed: true, mode: "off")
    else
      selection = selection!(raw, PRESET_FIELDS + %w[confirmed review_token])
      applied = store.apply_product_preset!(**actor_room, **selection)
    end
    render json: {applied_revision: applied.revision, setup: store.read_product_setup(**actor_room)}
  end

  # Explicit read of at most one current owner preview. No caller source
  # selection, history, synthetic editor controls or runtime activation.
  def result
    raise AiWorkspace::Errors::InvalidSelection unless request.query_parameters.empty?
    render json: AiWorkspace::DialogueSimulationJournal.new.read_pending_product_preview!(**actor_room)
  end

  # Restrictive action, including an unreadable stale pending result.
  # Exact optimistic identity; never interprets discard as approval.
  def discard_result
    raw = json_payload("result")
    return if performed?
    raise AiWorkspace::Errors::InvalidSelection unless raw.keys.sort == %w[confirmed expected_revision expected_sequence id] &&
      raw["confirmed"] == true && %w[id expected_revision expected_sequence].all? { |key|
        raw[key].instance_of?(Integer) && raw[key].between?(1, 9_007_199_254_740_991) }
    begin
      AiWorkspace::DialogueSimulationJournal.new.discard_product_result!(**actor_room, **raw.symbolize_keys)
    rescue AiWorkspace::Errors::InvalidSelection
      return render json: {error: "stale_product_result"}, status: :conflict
    end
    render json: {status: :discarded, preview_only: true, runtime_status: :unavailable,
      paid_authorized: false, send_authorized: false}
  end

  def peer
    render json: (pilot_request? ? store.review_pilot_peer(**actor_room) : store.review_product_peer(**actor_room))
  end

  def decide
    raw = json_payload("consent")
    return if performed?
    raise AiWorkspace::Errors::InvalidSelection unless raw.keys.sort == %w[confirmed expected_event_id expected_revision granted] &&
      raw["confirmed"] == true && [true, false].include?(raw["granted"]) &&
      raw["expected_revision"].instance_of?(Integer) && raw["expected_revision"].between?(1, 2_147_483_647) &&
      (raw["expected_event_id"].nil? || (raw["expected_event_id"].instance_of?(Integer) &&
        raw["expected_event_id"].between?(1, 9_007_199_254_740_991)))
    decision = if pilot_request?
      store.decide_pilot_peer!(**actor_room, **raw.symbolize_keys)
    else
      store.decide_product_peer!(**actor_room, **raw.symbolize_keys)
    end
    render json: decision
  end

  private

  def pilot_request?
    Rails.env.production?
  end

  def require_setup_access
    return if Rails.env.test? || Rails.env.development?
    return if pilot_request? && DemoAccessPolicy.pilot_setup_available? &&
      %w[show review update peer decide].include?(action_name)

    head :not_found
  end

  def private_response
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
  end

  def load_room!
    @room = Room.find_by(id: params[:room_id])
    return head :not_found unless @room
    return head :forbidden unless @room.direct_message? && @room.accessible_to?(current_user)
    return unless pilot_request?

    return head :forbidden unless pilot_cohort.restricted?(current_user) && pilot_cohort.valid?
    # Withdrawal still uses the stored membership and event after AI is off.
    return if %w[peer decide].include?(action_name)

    scope = AiWorkspace::DialoguePilotScope.current
    head :forbidden unless scope && scope.room_id == @room.id && scope.owner_id == current_user.id
  end

  def actor_room
    {actor: current_user, room: @room}
  end

  def store
    @store ||= AiWorkspace::DialoguePolicyStore.new
  end

  def json_payload(key)
    return head :unsupported_media_type unless request.media_type == "application/json"
    return head :payload_too_large if request.raw_post.bytesize > 12_000
    body = request.request_parameters
    raw = body[key]
    raise AiWorkspace::Errors::InvalidSelection unless body.keys == [key] && raw.is_a?(Hash)
    raw.to_hash
  end

  def selection!(raw, fields)
    # Older preview clients omit goal_source and retain their private-goal
    # semantics. New product UI explicitly chooses the shared purpose.
    if raw.key?("goal_source")
      raise AiWorkspace::Errors::InvalidSelection unless raw["goal_source"] == AiWorkspace::DialogueConfiguration::SHARED_GOAL
      fields = fields + ["goal_source"]
    end
    raise AiWorkspace::Errors::InvalidSelection unless raw.keys.sort == fields.sort
    schedule = raw["schedule"]
    raise AiWorkspace::Errors::InvalidSelection unless schedule.is_a?(Hash) && schedule.keys.sort == %w[timezone windows]
    # Preserve exact numeric bounds in the future browser JSON contract.
    raise AiWorkspace::Errors::InvalidSelection unless raw["max_spend_ticks"].instance_of?(Integer) &&
      raw["max_spend_ticks"].between?(1, 9_007_199_254_740_991)
    raw.symbolize_keys.merge(schedule: AiWorkspace::DialogueSchedule.new(
      timezone: schedule["timezone"], windows: schedule["windows"]))
  end

  def limit_reads
    enforce_request_limit(scope: "product-dialogue-setup-read", limit: 30, period: 60.seconds)
  end

  def limit_writes
    enforce_request_limit(scope: "product-dialogue-setup-write", limit: 12, period: 60.seconds)
  end
end
