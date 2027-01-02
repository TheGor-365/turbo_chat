# frozen_string_literal: true

# Independent, operator-owned admission boundary for the single existing pilot
# DM. It is not an AI switch: disabling Dialogue must never expose the cohort.
# No setting means the existing non-pilot behavior. A present but malformed or
# inconsistent setting denies discovery, membership ingress and room reads.
# Room membership is still mandatory; this policy can only narrow it.
# Do not admit real customers until websocket, activation and recovery gates
# are also accepted. Existing records are quarantined, never deleted.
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

    @owner_id = owner_id
    @room_id = room_id
    @user_ids = [owner_id, customer_id].sort.freeze
  end

  # Role for presentation only. Never grant from the DOM or the AI switch.
  # Keep the customer withdrawal path visible when the AI scope is off.
  def setup_role(actor:, room:)
    return unless DemoAccessPolicy.pilot_setup_available? && restricted?(actor) &&
      actor.persisted? && room.id == @room_id && valid?

    actor.id == @owner_id ? :owner : :customer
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
    relation = relation.registered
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

  # Shared relation for room lists, notifications, archive and direct ACL.
  # Existing membership is an intersection, never a grant from configuration.
  def accessible_rooms(relation, actor:)
    return relation.none unless actor&.persisted?

    private_ids = Participant.where(user_id: actor.id).select(:room_id)
    public_ids = Joinable.where(user_id: actor.id).select(:room_id)
    membership = Room.where(is_private: true, id: private_ids)
      .or(Room.where(is_private: false, id: public_ids))
    scoped = relation.where(id: membership.select(:id))
    return scoped unless configured?
    return scoped.none unless valid?
    return scoped.where(id: @room_id) if restricted?(actor)

    unmixed_rooms(scoped)
  end

  def public_rooms(relation, actor:)
    return relation unless configured?
    return relation.none unless other_rooms_allowed?(actor)

    unmixed_rooms(relation)
  end

  def private_groups(relation, actor:)
    return relation unless configured?
    return relation.none unless other_rooms_allowed?(actor)

    unmixed_rooms(relation)
  end

  def group_candidates(relation, actor:, room:)
    return relation.registered unless configured?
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

  # A departed pilot actor may have left messages, reactions, shared AI
  # context or durable artifacts. Their old room is still mixed. Pending
  # invitations alone are not historical access and remain separately filtered.
  def unmixed_rooms(relation)
    scoped = relation.where.not(id: @room_id)
      .where.not(id: Room.where(owner_id: @user_ids).select(:id))
      .where.not(id: Participant.where(user_id: @user_ids).select(:room_id))
      .where.not(id: Joinable.where(user_id: @user_ids).select(:room_id))
    # The normal message model forbids cross-room replies. Quarantine
    # legacy corrupt references as well, instead of rendering a foreign quote.
    cohort_messages = Message.where(user_id: @user_ids).or(Message.where(room_id: @room_id))
    scoped = scoped.where.not(id: Message.where(reply_to_id: cohort_messages.select(:id)).select(:room_id))
    exclude_provenance(scoped, inside: true)
  end

  def exclude_provenance(relation, inside:)
    filter = lambda do |source, field|
      inside ? source.where(field => @user_ids) : source.where.not(field => @user_ids)
    end
    sources = [
      [Message, :user_id], [AiKnowledgeAsset, :owner_id], [AiDeliverable, :owner_id],
      [RoomAiInstructionRevision, :editor_id], [AiRoomSharedWritingPreference, :editor_id],
      [AiDialoguePolicyRevision, :user_id], [AiDialoguePolicyRevision, :peer_id],
      [AiEvidenceReviewEvent, :reviewer_id], [AiRoomContextConsent, :user_id],
      [Notification, :user_id], [ConversationReadState, :user_id],
      [PrivateGroupInvitation.where(status: "accepted"), :user_id],
      [PrivateGroupInvitation.where(status: "accepted"), :invited_by_id]
    ]
    scoped = sources.reduce(relation) do |result, (source, field)|
      result.where.not(id: filter.call(source, field).select(:room_id))
    end
    reaction_message_ids = filter.call(MessageReaction, :user_id).select(:message_id)
    scoped.where.not(id: Message.where(id: reaction_message_ids).select(:room_id))
  end

  def exact_room
    return unless @room_id

    # Conversely, historical content from a third actor in the proposed DM
    # is not safe just because its CURRENT participant rows match.
    candidates = exclude_provenance(Room.where(id: @room_id), inside: false)
      .where.not(id: RoomAiInstructionRevision.where(editor_id: nil).select(:room_id))
      .where.not(id: AiRoomSharedWritingPreference.where(editor_id: nil).select(:room_id))
    room = candidates.find_by(id: @room_id)
    return unless room&.direct_message? &&
      (room.owner_id.nil? || @user_ids.include?(room.owner_id)) &&
      room.name == "private_#{@user_ids.join('_')}" &&
      room.participants.order(:user_id).pluck(:user_id) == @user_ids &&
      !room.joinables.exists? &&
      !room.messages.where.not(reply_to_id: nil)
        .where.not(reply_to_id: Message.where(room_id: @room_id).select(:id)).exists? &&
      User.where(id: @user_ids).count == 2

    room
  end
end
