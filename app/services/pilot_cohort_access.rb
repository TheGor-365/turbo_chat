# frozen_string_literal: true

# Independent, operator-owned admission boundary for the single existing pilot
# DM. It is not an AI switch: disabling Dialogue must never expose the cohort.
# No setting means the existing non-pilot behavior. A present but malformed or
# inconsistent setting denies the discovery and membership ingress paths.
# This boundary is NOT sufficient to admit real customers until the remaining
# legacy membership, direct-resource, websocket and recovery gates are closed.
class PilotCohortAccess
  ENV_KEY = "TURBO_CHAT_PILOT_COHORT"
  FORMAT = /\A([1-9]\d{0,15}):([1-9]\d{0,15}):([1-9]\d{0,15})\z/
  MAX_ID = 9_007_199_254_740_991

  def initialize(raw = ENV[ENV_KEY])
    @configured = !raw.nil?
    match = FORMAT.match(raw.to_s)
    return unless match

    room_id, owner_id, customer_id = match.captures.map(&:to_i)
    return unless [room_id, owner_id, customer_id].all? { |id| id <= MAX_ID } &&
      owner_id != customer_id

    @room_id = room_id
    @user_ids = [owner_id, customer_id].sort.freeze
  end

  def configured?
    @configured
  end

  def valid?
    return true unless configured?
    return @valid if defined?(@valid)

    @valid = @room_id.present? && exact_room.present?
  end

  def restricted?(actor)
    configured? && @user_ids&.include?(actor&.id) == true
  end

  def people(relation, actor:)
    return relation unless configured?
    return relation.none unless valid? && actor&.persisted?

    restricted?(actor) ? relation.where(id: @user_ids) : relation.where.not(id: @user_ids)
  end

  # A pilot actor may reopen the one already provisioned DM, not create it
  # using user-supplied IDs or the ordinary public conversation creation path.
  def existing_direct_room(actor, recipient)
    return unless configured? && valid? && restricted?(actor) && restricted?(recipient)
    return if actor.id == recipient.id

    exact_room
  end

  def other_rooms_allowed?(actor)
    !configured? || (valid? && actor&.persisted? && !restricted?(actor))
  end

  def public_rooms(relation, actor:)
    return relation unless configured?
    return relation.none unless other_rooms_allowed?(actor)

    relation.where.not(id: Room.where(owner_id: @user_ids).select(:id))
      .where.not(id: Joinable.where(user_id: @user_ids).select(:room_id))
  end

  def private_groups(relation, actor:)
    return relation unless configured?
    return relation.none unless other_rooms_allowed?(actor)

    relation.where.not(id: Room.where(owner_id: @user_ids).select(:id))
      .where.not(id: Participant.where(user_id: @user_ids).select(:room_id))
  end

  def group_candidates(relation, actor:, room:)
    return relation unless configured?
    return relation.none unless private_groups(Room.private_groups, actor: actor).exists?(room.id)

    people(relation, actor: actor)
  end

  def invitations(relation, actor:)
    return relation unless configured?
    return relation.none unless other_rooms_allowed?(actor)

    relation.where(room_id: private_groups(Room.private_groups, actor: actor).select(:id))
      .where.not(invited_by_id: @user_ids)
  end

  private

  def exact_room
    return unless @room_id

    room = Room.find_by(id: @room_id)
    return unless room&.direct_message? &&
      room.name == "private_#{@user_ids.join('_')}" &&
      room.participants.order(:user_id).pluck(:user_id) == @user_ids &&
      User.where(id: @user_ids).count == 2

    room
  end
end
