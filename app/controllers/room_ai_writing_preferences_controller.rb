# frozen_string_literal: true

# Save only the authenticated user's writing choices for an accessible room.
# No AI provider, history context, shared consent or message Send is invoked.
class RoomAiWritingPreferencesController < ApplicationController
  FIELDS = %w[profile_id writing_style language tone].freeze
  Custom = AiWorkspace::RoomCustomWritingPreferences

  before_action :authenticate_user!
  before_action :load_room!
  before_action :limit_updates, only: :update

  def show
    payload = @room.with_lock do
      authorize_current_member!
      preference = active_preference
      { configured: preference.present?, preference: preference&.public_snapshot,
        custom: custom_snapshot }
    end
    render json: payload
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  end

  def effective
    payload = @room.with_lock do
      authorize_current_member!
      resolved = AiWorkspace::WritingPreferenceResolver.for(user: current_user, room: @room)
      { configured: resolved.room_configured, source: resolved.source,
        preference: resolved.effective, shared_revision: resolved.shared_revision,
        custom: custom_snapshot }
    end
    render json: payload
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  end

  def update
    raw = params[:preference]
    return head :unprocessable_entity unless raw.is_a?(ActionController::Parameters)
    return head :unprocessable_entity unless raw.keys.sort == FIELDS.sort

    attributes = raw.permit(*FIELDS).to_h.symbolize_keys
    return head :unprocessable_entity unless attributes[:profile_id].nil? ||
      AiRoomWritingPreference::PROFILE_IDS.include?(attributes[:profile_id])
    return head :unprocessable_entity unless
      AiRoomWritingPreference::WRITING_STYLE_IDS.include?(attributes[:writing_style]) &&
      AiRoomWritingPreference::LANGUAGES.include?(attributes[:language]) &&
      AiRoomWritingPreference::TONES.include?(attributes[:tone])

    payload = @room.with_lock do
      authorize_current_member!
      slot = custom_snapshot
      check_revision!(slot)
      preference = active_preference || AiRoomWritingPreference.new(user: current_user, room: @room)
      previous = preference.persisted? ? preference.public_snapshot : nil
      preference.assign_attributes(attributes)
      preference.save!
      next_snapshot = preference.public_snapshot
      # Save explicit Custom edits, or preserve a verified active legacy Custom
      # before switching to a named profile. Never infer inactive history.
      if next_snapshot[:profile_id].nil?
        # Old clients may create the first slot or repeat an identical write,
        # but cannot overwrite another device's existing slot without a revision.
        if !params.key?(:custom_revision) && slot[:configured] &&
            slot[:preference] != next_snapshot
          raise Custom::Conflict
        end
        slot = write_custom!(slot, next_snapshot)
      elsif !slot[:configured] && previous && previous[:profile_id].nil?
        slot = write_custom!(slot, previous)
      end
      { configured: true, preference: next_snapshot, custom: slot }
    end
    render json: payload
  rescue ActiveRecord::RecordInvalid, AiWorkspace::Errors::InvalidPreset
    head :unprocessable_entity
  rescue Custom::Conflict
    head :conflict
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  end

  # Reset the active override only; remembered Custom remains independent.
  def destroy
    payload = @room.with_lock do
      authorize_current_member!
      slot = custom_snapshot
      check_revision!(slot)
      previous = active_preference&.public_snapshot
      if !slot[:configured] && previous && previous[:profile_id].nil?
        slot = write_custom!(slot, previous)
      end
      AiRoomWritingPreference.where(user: current_user, room: @room).delete_all
      inherited = AiWorkspace::WritingPreferenceResolver.for(user: current_user, room: @room)
      { configured: inherited.room_configured, source: inherited.source,
        preference: inherited.effective, shared_revision: inherited.shared_revision,
        custom: slot }
    end
    render json: payload
  rescue ActiveRecord::RecordInvalid, AiWorkspace::Errors::InvalidPreset
    head :unprocessable_entity
  rescue Custom::Conflict
    head :conflict
  rescue AiWorkspace::Errors::Unauthorized
    head :forbidden
  end

  private

  def active_preference
    AiRoomWritingPreference.find_by(user: current_user, room: @room)
  end

  def custom_snapshot
    Custom.read(room: @room, actor: current_user)
  end

  def write_custom!(slot, snapshot)
    Custom.write(room: @room, actor: current_user, attributes: snapshot,
      expected_revision: slot.fetch(:revision))
  end

  def check_revision!(slot)
    return unless params.key?(:custom_revision)
    revision = params[:custom_revision]
    unless revision.instance_of?(Integer) && revision >= 0
      raise AiWorkspace::Errors::InvalidPreset
    end
    raise Custom::Conflict unless revision == slot.fetch(:revision)
  end

  def authorize_current_member!
    raise AiWorkspace::Errors::Unauthorized unless @room.accessible_to?(current_user)
  end

  def load_room!
    @room = Room.find_by(id: params[:room_id])
    return head :not_found unless @room
    return head :forbidden unless @room.accessible_to?(current_user)

    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
  end

  def limit_updates
    enforce_request_limit(scope: "ai-writing-preferences", limit: 15, period: 60.seconds)
  end
end
