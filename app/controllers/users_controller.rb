class UsersController < ApplicationController
  before_action :authenticate_user!
  before_action :limit_direct_room_creation, only: :start_conversation

  # A conversation is created only by POST; GET /user/:id no longer mutates DB.
  # The browser uses a CSRF-protected button and is redirected to the room.
  def start_conversation
    recipient = pilot_cohort.people(User.all, actor: current_user).find_by(id: params[:id])
    return head :not_found unless recipient
    return redirect_to rooms_path, status: :see_other if recipient == current_user

    if pilot_cohort.restricted?(current_user)
      room = pilot_cohort.existing_direct_room(current_user, recipient)
      return head :not_found unless room
      return redirect_to room_path(room), status: :see_other
    end

    ids = [current_user.id, recipient.id].sort
    room_name = "private_#{ids.join('_')}"
    room = Room.create_private_room([current_user, recipient], room_name)
    RoomInboxChannel.notify(current_user)
    RoomInboxChannel.notify(recipient)

    redirect_to room_path(room), status: :see_other
  end

  private

  def limit_direct_room_creation
    enforce_request_limit(scope: "direct-room-create", limit: 10, period: 60.seconds)
  end
end
