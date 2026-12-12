# frozen_string_literal: true

module AiWorkspace
  # C2-READY-04b.6a / DIA3–4: internal, explicitly invoked preview cycle.
  # Discover work in the existing durable journal, not client-selected
  # source IDs or an in-memory queue. One bounded action per scope per
  # page. Cursor is traversal only; every action rederives authority.
  # No scheduler, public endpoint, model output, paid claim or Send.
  class DialogueProductCycle
    MAX_SCOPES = 8
    STATES = (DialogueOfflinePoller::NEXT_EVENTS.keys + %w[policy_checked awaiting_approval]).freeze
    ROOM_COLUMN = "ai_dialogue_policy_revisions.room_id"
    OWNER_COLUMN = "ai_dialogue_policy_revisions.user_id"
    ScopeOutcome = Struct.new(:room_id, :owner_id, :status, keyword_init: true)
    Page = Struct.new(:outcomes, :next_cursor, keyword_init: true) do
      def paid_authorized? = false
      def send_authorized? = false
    end

    def run_page!(limit: MAX_SCOPES, cursor: nil)
      raise Errors::Unauthorized unless Rails.env.test? || Rails.env.development?
      invalid! unless limit.instance_of?(Integer) && limit.between?(1, MAX_SCOPES)
      invalid! unless cursor.nil? || (cursor.instance_of?(Array) && cursor.size == 2 &&
        cursor.all? { |id| id.instance_of?(Integer) && id.between?(1, 9_007_199_254_740_991) })

      # Never hold a global transaction while acquiring individual room
      # locks. New arrivals before the cursor are visited on the next
      # complete sweep. A blocked older scope cannot monopolize a page.
      ActiveRecord::Base.uncached do
        keys = discover(limit, cursor)
        selected = keys.first(limit)
        outcomes = selected.map do |room_id, owner_id|
          ScopeOutcome.new(room_id: room_id, owner_id: owner_id,
            status: visit(room_id, owner_id)).freeze
        end.freeze
        Page.new(outcomes: outcomes,
          next_cursor: keys.size > limit ? selected.last.freeze : nil).freeze
      end
    end

    private

    def discover(limit, cursor)
      relation = AiDialogueSimulationEvent.joins(ai_dialogue_simulation: :ai_dialogue_policy_revision)
        .where(ai_dialogue_policy_revisions: {publication_origin: "product_setup", mode: "suggest"})
        .where.not(ai_dialogue_simulations: {activation_event_id: nil})
        .where(state: STATES).where(DialogueOfflinePoller::LATEST_ONLY)
      if cursor
        relation = relation.where("(#{ROOM_COLUMN}, #{OWNER_COLUMN}) > (?, ?)", *cursor)
      end
      relation.distinct.order(Arel.sql("#{ROOM_COLUMN}, #{OWNER_COLUMN}"))
        .limit(limit + 1).pluck(Arel.sql(ROOM_COLUMN), Arel.sql(OWNER_COLUMN))
    end

    def visit(room_id, owner_id)
      actor = User.find_by(id: owner_id)
      room = Room.find_by(id: room_id)
      return :blocked unless actor && room&.direct_message? && room.accessible_to?(actor)

      args = {actor: actor, room: room}
      journal = DialogueSimulationJournal.new
      # Pending result is a barrier, not a new generation request.
      if journal.observe_pending_product_result!(**args)
        return :retired if journal.retire_next_stale_product_result!(**args)
        return :awaiting_review
      end
      return :retired if journal.retire_next_stale_product_candidate!(**args)

      # Checked head is observed via the canonical evidence compiler.
      # Its fingerprint and source content never leave this cycle.
      return :checked if DialogueEvidenceObservation.new.observe_next_product!(**args)

      # No checked or pending result: advance at most one planning step
      # through the existing worker. A nil step may mean debounce or a
      # temporarily unavailable dependency, not successful completion.
      steps = DialogueProductWorker.new.run_batch!(**args, limit: 1)
      steps.empty? ? :deferred : :progress
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      # A concurrent state/permission change does not abort other scopes
      # or create a new authority. Unexpected DB/infrastructure failures
      # deliberately propagate to the future runner.
      :blocked
    end

    def invalid!
      raise Errors::InvalidSelection, "Invalid product cycle page."
    end
  end
end
