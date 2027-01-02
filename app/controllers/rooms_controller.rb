class RoomsController < ApplicationController
  include RoomsHelper
  # Background probes must never reinstall an old CookieStore response over
  # a concurrent logout/login in another tab, including on Warden failure.
  prepend_before_action :skip_composer_context_session_commit, only: %i[composer_draft_context guest_access]
  before_action :authenticate_user!
  before_action :limit_room_changes, only: [:create, :join, :leave]
  before_action :limit_searches, only: :search
  before_action :limit_room_switcher, only: :switcher

  SWITCHER_PAGE_SIZE = 50

  def guest_access
    visit = operator_visit
    return render json: {active: false} unless visit.active?

    choice = GuestAssistantChoice.new(visit).read
    result = {active: true}
    result[:assistant] = choice.slice(:state, :revision) unless choice[:state] == "off"
    render json: result
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def revoke_guest_access
    operator_visit.revoke!
    render json: {active: false}
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def index
    load_sidebar
    # The +turbo_frame index variant is exclusively for a room's message
    # history. An inbox navigation carrying a stale Turbo-Frame header must
    # never render that variant (which requires @messages and @pagy).
    render "index", variants: []
  end

  # A server-authoritative, per-user inbox snapshot keeps multiple tabs
  # synchronized without exposing message bodies in websocket events.
  def inbox
    load_inbox
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"

    render json: {
      direct: render_to_string(partial: "rooms/inbox_direct", formats: [:html]),
      public: render_to_string(partial: "rooms/inbox_public", formats: [:html]),
      groups: render_to_string(partial: "rooms/inbox_private_groups", formats: [:html]),
      invitations: render_to_string(partial: "rooms/private_group_invitations", formats: [:html]),
      directory: render_to_string(partial: "rooms/public_directory", formats: [:html],
        locals: { rooms: @discoverable_rooms }),
      notifications: render_to_string(partial: "notifications/nav", formats: [:html],
        locals: { count: @notification_count })
    }
  end

  # Separate membership-scoped directory: never reuse the unread-filtered
  # inbox or public discovery list. Keyset pagination has no hidden 50-room cap.
  def switcher
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    visibility = params[:visibility]
    return head :bad_request unless %w[private public].include?(visibility)

    after_id = switcher_id(:after_id)
    current_id = switcher_id(:current_id)
    return head :bad_request if after_id == false || current_id == false

    scope = pilot_cohort.accessible_rooms(
      Room.where(is_private: visibility == "private"), actor: current_user)
    # Pin the current room only after the SAME membership predicate. A
    # forged current_id or cursor cannot expose a nonmember room.
    current = scope.find_by(id: current_id) if current_id
    page_scope = current ? scope.where.not(id: current.id) : scope
    page_scope = page_scope.where("rooms.id > ?", after_id) if after_id
    page = page_scope.order(:id).limit(SWITCHER_PAGE_SIZE + 1).to_a
    more = page.length > SWITCHER_PAGE_SIZE
    page = page.first(SWITCHER_PAGE_SIZE)

    # Fetch only peers of the bounded set of direct messages. Never return
    # internal private_* names, addresses, message bodies or membership lists.
    direct_ids = (page + [current].compact).select(&:direct_message?).map(&:id)
    peers = Participant.where(room_id: direct_ids).where.not(user_id: current_user.id)
      .includes(:user).order(:id).group_by(&:room_id)
    row = ->(room) {
      label = if room.direct_message?
        peers[room.id]&.first&.user&.chat_label || t("ui.conversation.direct_conversation")
      else
        room.name
      end
      { id: room.id, label: label, path: room_path(room) }
    }

    render json: { visibility: visibility, current: current && row.call(current),
      rooms: page.map(&row), next_after_id: more ? page.last.id : nil }
  end

  # A stale document may ask whether its local namespace is still current.
  # Do not allocate a namespace or return conversation content on this route.
  def composer_draft_context
    room = Room.find_by(id: params[:id])
    return head :forbidden unless room&.accessible_to?(current_user)

    context = ComposerDraftScope.for_room(session: session, actor: current_user,
      room: room, allocate: false)
    return head :conflict unless context

    render json: context
  end

  def show
    @single_room = Room.find(params[:id])
    return head :forbidden unless @single_room.accessible_to?(current_user)
    response.headers["Cache-Control"] = "private, no-store"

    if GuestVisit.available? && @single_room.direct_message?
      @guest_visit = GuestVisit.find_by(operator: current_user, room: @single_room)
    end
    @message = Message.new

    # Search links open a bounded history window containing the exact hit.
    # A message ID from a different room is never resolved globally.
    if params[:focus].present?
      focus_id = params[:focus].to_s
      return head :bad_request unless focus_id.match?(/\A[1-9]\d{0,17}\z/)

      @focused_message = @single_room.messages.find_by(id: focus_id.to_i)
      return head :not_found unless @focused_message
    end

    pagy_messages = @single_room.messages.includes(:user, :message_reactions, reply_to: :user)
    pagy_messages = pagy_messages.where("messages.id <= ?", @focused_message.id) if @focused_message
    pagy_messages = pagy_messages.order(created_at: :desc, id: :desc)
    @pagy, messages = pagy(pagy_messages, items: 10)
    @messages = messages.reverse

    @room_notification_muted = ConversationNotificationPreference.muted_for?(current_user, @single_room)
    if @single_room.owned_by?(current_user)
      @group_invite_candidates = pilot_cohort.group_candidates(
        User.where.not(id: @single_room.participants.select(:user_id)),
        actor: current_user, room: @single_room).order(:id).limit(30)
    end

    @conversation_title = if @single_room.direct_message?
      @single_room.participants.includes(:user).find { |participant| participant.user_id != current_user.id }&.user&.chat_label || "Direct conversation"
    else
      @single_room.name
    end

    # Prepare non-authenticating metadata only on an authorized room render.
    # No draft text is accepted, returned or written by the server.
    @composer_draft_context = ComposerDraftScope.for_room(session: session,
      actor: current_user, room: @single_room)
    load_sidebar
    render "index"
  end

  def create
    return head :forbidden unless pilot_cohort.other_rooms_allowed?(current_user)

    # Signed-in members may create public rooms. Privileged attributes are
    # fixed server-side; a forged form cannot create an invite-only room or DM.
    @room = Room.new(name: params.require(:room).fetch(:name),
      kind: "public_room", is_private: false, owner: current_user)
    if @room.save
      @room.joinables.find_or_create_by!(user: current_user)
      RoomInboxChannel.notify(current_user)
      redirect_to room_path(@room)
    else
      load_sidebar
      render "index", status: :unprocessable_entity
    end
  end

  def search
    # Public = discover joinable rooms. Private = search only the user's own
    # invite-only groups; never publish another group's title or membership.
    private_space = params[:space] == "private"
    @rooms = private_space ? search_private_groups : search_rooms

    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: [
          turbo_stream.update(
            private_space ? "private_search_results" : "search_results",
            partial: private_space ? "rooms/private_search_results" : "rooms/search_results",
            locals: { rooms: @rooms }
          )
        ]
      end
    end
  end

  def join
    @room = pilot_cohort.public_rooms(Room.public_rooms, actor: current_user).find_by(id: params[:id])
    return head :not_found unless @room

    # Messages posted before a user joins (or while they were away) remain
    # visible as history, but must not become new unread messages. Capture
    # the boundary BEFORE creating membership, so concurrent new messages
    # delivered to the newly joined member are not accidentally consumed.
    last_before_join = @room.messages.order(id: :desc).first
    membership = @room.joinables.find_or_create_by!(user: current_user)
    if membership.previously_new_record? && last_before_join
      read_state = ConversationReadState.create_or_find_by!(room: @room, user: current_user)
      read_state.advance_to!(last_before_join)

      # Previously generated events remain in the activity log as read,
      # rather than resurfacing as new alerts after Leave -> Join.
      Notification.visible_to(current_user).unread
        .where(room_id: @room.id)
        .where("message_id <= ?", last_before_join.id)
        .update_all(read_at: Time.current, updated_at: Time.current)
    end

    RoomInboxChannel.notify(current_user)
    redirect_to room_path(@room)
  end

  def leave
    @room = Room.public_rooms.find(params[:id])
    return head :not_found if pilot_cohort.configured? && !@room.accessible_to?(current_user)

    current_user.joined_rooms.delete(@room)
    RoomInboxChannel.notify(current_user)
    # Existing sockets may hold a previously permitted subscription. Force
    # reconnect so the channel checks current membership again.
    ActionCable.server.remote_connections.where(current_user: current_user).disconnect
    redirect_to rooms_path, status: :see_other
  end

  private

  def operator_visit
    raise ActiveRecord::RecordNotFound unless GuestVisit.available?
    visit = GuestVisit.find_by!(operator: current_user, room_id: params[:id])
    raise ActiveRecord::RecordNotFound unless visit.room.accessible_to?(current_user)
    visit
  end

  def skip_composer_context_session_commit
    request.session_options[:skip] = true
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
  end

  def load_sidebar
    @room ||= Room.new
    @space_view = if %w[public private].include?(params[:space])
      params[:space]
    elsif @single_room&.private_group?
      "private"
    else
      "public"
    end
    @rooms = search_rooms
    # Search by public display name only; never query or expose login emails.
    # Keep the familiar short demo list until the user enters an explicit search.
    @people_query = params[:people].to_s.squish
    # People search is discovery, not a second copy of existing DM threads.
    # Do not list every user by default; existing chats live in Private chats.
    @users = if params.key?(:people) && @people_query.length.between?(2, 48)
      directory = pilot_cohort.people(User.all_except(current_user), actor: current_user)
      if (fallback = /\AMember #([1-9]\d{0,17})\z/i.match(@people_query))
        # Accounts without an optional display name are shown as "Member #ID".
        # The exact visible label must also be searchable; never search emails.
        directory.where(id: fallback[1].to_i, display_name: nil).limit(1).to_a
      else
        sanitized = ActiveRecord::Base.sanitize_sql_like(@people_query)
        directory.where("display_name ILIKE ?", "%#{sanitized}%")
          .order(:id).limit(20).to_a
      end
    else
      []
    end
    load_inbox
  end

  def load_inbox
    @notification_count = Notification.visible_to(current_user).unread.count

    # The room directory is distinct from the joined inbox: public names and
    # Join buttons may be browsed without membership, but no history or unread
    # counts are exposed. Exclude joined rooms with a SQL subquery, not pluck.
    @discoverable_rooms = pilot_cohort.public_rooms(Room.public_rooms, actor: current_user)
      .where.not(id: current_user.joined_rooms.select(:id))
      .order(name: :asc, id: :asc)
      .limit(12)

    # Apply Unread to all authorized conversations BEFORE the bounded list
    # window. Filtering only the newest 50 would hide an older unread room
    # behind 50 more recently active, already-read conversations.
    @inbox_filter = params[:inbox] == "unread" ? "unread" : "all"
    accessible = pilot_cohort.accessible_rooms(Room.all, actor: current_user)
    public_scope = accessible.public_rooms
    direct_scope = accessible.direct_messages.includes(participants: :user)
    group_scope = accessible.private_groups

    if @inbox_filter == "unread"
      # A membership-scoped EXISTS predicate uses the same per-user cursor as
      # badges. It avoids building or filtering unbounded Room collections.
      unread_exists = <<~SQL.squish
        EXISTS (
          SELECT 1 FROM messages
          LEFT JOIN conversation_read_states AS read_cursors
            ON read_cursors.room_id = messages.room_id
           AND read_cursors.user_id = :viewer_id
          WHERE messages.room_id = rooms.id
            AND messages.user_id != :viewer_id
            AND messages.id > COALESCE(read_cursors.last_read_message_id, 0)
        )
      SQL
      public_scope = public_scope.where(unread_exists, viewer_id: current_user.id)
      direct_scope = direct_scope.where(unread_exists, viewer_id: current_user.id)
      group_scope = group_scope.where(unread_exists, viewer_id: current_user.id)
    end

    @joined_rooms = public_scope.order(last_message_at: :desc, id: :desc).limit(50)
    @direct_rooms = direct_scope.order(last_message_at: :desc, id: :desc).limit(50)
    @private_group_rooms = group_scope.order(last_message_at: :desc, id: :desc).limit(50)
    @pending_private_invitations = pilot_cohort.invitations(
      PrivateGroupInvitation.pending.where(user: current_user), actor: current_user)
      .includes(:room, :invited_by).order(created_at: :desc).limit(20)

    visible_room_ids = (@joined_rooms.map(&:id) + @direct_rooms.map(&:id) +
      @private_group_rooms.map(&:id)).uniq
    @unread_counts = if visible_room_ids.empty?
      {}
    else
      reader_join = Message.sanitize_sql_array([
        "LEFT JOIN conversation_read_states ON conversation_read_states.room_id = messages.room_id AND conversation_read_states.user_id = ?",
        current_user.id
      ])
      Message.where(room_id: visible_room_ids)
        .where.not(user_id: current_user.id)
        .joins(reader_join)
        .where("messages.id > COALESCE(conversation_read_states.last_read_message_id, 0)")
        .group("messages.room_id").count
    end
  end

  def limit_room_changes
    enforce_request_limit(scope: "room-change", limit: 15, period: 60.seconds)
  end

  def switcher_id(key)
    return nil unless params.key?(key)
    value = params[key]
    return false unless value.is_a?(String) && value.match?(/\A[1-9]\d{0,17}\z/)
    value.to_i
  end

  def limit_room_switcher
    enforce_request_limit(scope: "room-switcher", limit: 60, period: 60.seconds)
  end

  def limit_searches
    enforce_request_limit(scope: "room-search", limit: 30, period: 60.seconds)
  end

end
