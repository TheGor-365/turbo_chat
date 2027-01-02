# Only the active browser's peer may opt into a synthetic review. A context
# grant does not approve a policy, activate intake, authorize spend or Send.
class GuestAssistantChoice
  Conflict = AiWorkspace::DialoguePolicyStore::Conflict

  def initialize(visit)
    @visit = visit
    @store = AiWorkspace::DialoguePolicyStore.new
  end

  def read
    @visit.with_lock do
      @visit.verify!
      snapshot
    end
  end

  def decide!(action, version)
    @visit.with_lock do
      @visit.verify!
      @visit.room.with_lock do
        state = snapshot
        raise Conflict unless version == state[:version]
        case action
        when "context"
          raise Conflict unless state[:state] == "off"
          @context.grant!
        when "approve"
          raise Conflict unless state[:state] == "review"
          decide_policy!(true)
        when "withdraw"
          raise Conflict if state[:state] == "off"
          withdraw!
        else
          raise Conflict
        end
        snapshot
      end
    end
  end

  # Called under the visit lock before either party closes the conversation.
  def withdraw!
    snapshot
    decide_policy!(false) if @review&.fetch(:withdraw_available, false)
    @context.revoke! if @context.enabled?
  end

  private

  def snapshot
    @context = AiRoomContextConsent.find_or_initialize_by(room: @visit.room, user: @visit.visitor)
    @review = if @context.enabled?
      @store.review_product_peer(actor: @visit.visitor, room: @visit.room)
    end
    state = if !@context.enabled?
      "off"
    elsif @review[:status] != :configured
      "waiting"
    elsif @review[:withdraw_available]
      "approved"
    elsif @review[:grant_available] && @review[:configured_mode] == "suggest"
      "review"
    else
      "waiting"
    end
    terms = (@review || {}).slice(:revision, :max_turns, :max_duration_seconds)
    binding = [@visit.id, @context.updated_at&.utc&.iso8601(6), state, terms, @review&.dig(:expected_event_id)]
    terms.merge(state: state, version: Digest::SHA256.hexdigest(binding.to_json))
  end

  def decide_policy!(granted)
    @store.decide_product_peer!(actor: @visit.visitor, room: @visit.room,
      expected_revision: @review.fetch(:revision), expected_event_id: @review[:expected_event_id],
      granted: granted, confirmed: true)
  end
end
