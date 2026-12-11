# frozen_string_literal: true

module AiWorkspace
  # DIA5b: explicit synthetic setup authority, distinct from worker scope.
  # It can publish policy revisions and record an independent peer decision,
  # but cannot schedule a worker, authorize a provider, reserve funds or Send.
  # A bootstrap scope must not depend on an existing consent grant.
  class DialogueOfflineConfiguration
    ENV_KEY = "TURBO_CHAT_OFFLINE_DIALOGUE_CONFIG_SCOPE"
    FORMAT = /\A([1-9][0-9]{0,17}):([1-9][0-9]{0,17}):([1-9][0-9]{0,17}):([1-9][0-9]{0,17})\z/
    BASE_KEYS = %w[confirmed expected_revision mode].freeze
    ACTIVE_KEYS = %w[goal_revision max_duration_seconds max_spend_ticks max_turns schedule script].freeze
    OPTIONAL_KEYS = %w[instruction_revision knowledge_receipt].freeze
    MAX_INT = 2_147_483_647
    MAX_BIGINT = 9_223_372_036_854_775_807

    # Presentation eligibility only; each GET/PATCH still revalidates scope.
    def owner_scope?(actor:, room:)
      with_scope(actor, room) { true }
    rescue Errors::Unauthorized
      false
    end

    def peer_scope?(actor:, room:)
      with_scope(actor, room, role: :peer) { true }
    rescue Errors::Unauthorized
      false
    end

    def read(actor:, room:)
      with_scope(actor, room) do |current, _peer|
        snapshot(DialoguePolicyStore.new.read(actor: actor, room: current), current, actor)
      end
    end

    # Explicit owner-only editor projection. Ordinary GET/PATCH snapshots
    # remain metadata-only; no private script or source reference is exposed
    # to the peer or to a replaced membership.
    def read_editor(actor:, room:)
      with_scope(actor, room) do |current, peer|
        policy = DialoguePolicyStore.new.read(actor: actor, room: current)
        configuration = policy.configuration
        validate_editor_membership!(policy, current, actor, peer)
        raise Errors::InvalidSelection unless policy.off? || configuration&.script
        goal = AiConversationGoal.find_by(room: current, user: actor, active: true)
        editor = {current_goal_revision: goal&.revision,
          current_goal_source: :personal_dialogue_goal, configuration: nil}
        if configuration
          knowledge = configuration.knowledge_receipt
          knowledge_state = knowledge ? :current : :not_selected
          if knowledge
            begin
              KnowledgeAssets.new.revalidate!(room: current, actor: actor, receipt: knowledge)
            rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
              knowledge = nil
              knowledge_state = :stale
            end
          end
          instruction_state = :not_selected
          if configuration.instruction_revision
            begin
              instruction = RoomInstructionGoal.load!(room: current, actor: actor,
                expected_revision: configuration.instruction_revision)
              instruction_state = instruction.sha256 == configuration.instruction_sha256 ? :current : :stale
            rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
              instruction_state = :stale
            end
          end
          editor[:configuration] = {
            schedule: {timezone: configuration.schedule.timezone, windows: configuration.schedule.windows},
            script: configuration.script.definition,
            instruction_revision: configuration.instruction_revision,
            instruction_state: instruction_state,
            knowledge_receipt: knowledge, knowledge_state: knowledge_state
          }.freeze
        end
        snapshot(policy, current, actor).merge(editor: editor.freeze).freeze
      end
    end

    # Explicit, read-only dependency review for the synthetic owner editor.
    # The existing store revalidates these exact revisions/receipt on publish.
    # No dependency selection, consent or runtime authorization is persisted.
    def review_dependencies(actor:, room:, payload:)
      with_scope(actor, room) do |current, peer|
        unless payload.instance_of?(Hash) && payload.keys.sort ==
            %w[expected_revision goal_revision instruction_revision knowledge_ids] &&
            integer?(payload["expected_revision"], 0, MAX_INT - 1) &&
            integer?(payload["goal_revision"], 1, MAX_INT) &&
            (payload["instruction_revision"].nil? || integer?(payload["instruction_revision"], 1, MAX_INT)) &&
            (payload["knowledge_ids"] == [] || KnowledgeAssets.valid_ids?(payload["knowledge_ids"]))
          raise Errors::InvalidSelection
        end
        policy = DialoguePolicyStore.new.read(actor: actor, room: current)
        raise DialoguePolicyStore::Conflict unless policy.revision == payload["expected_revision"]
        validate_editor_membership!(policy, current, actor, peer)
        raise Errors::InvalidSelection if policy.off? && policy.revision.positive?
        PersonalEnablement.authorize!(actor: actor)
        RoomContextAccess.new.authorize!(room: current, actor: actor)
        goal = AiConversationGoal.find_by(room: current, user: actor,
          active: true, revision: payload["goal_revision"])
        raise Errors::InvalidSelection unless goal
        instruction = if payload["instruction_revision"]
          RoomInstructionGoal.load!(room: current, actor: actor, expected_revision: payload["instruction_revision"])
        end
        knowledge = unless payload["knowledge_ids"].empty?
          KnowledgeAssets.new.prepare!(room: current, actor: actor, ids: payload["knowledge_ids"])
        end
        {revision: policy.revision, goal_source: :personal_dialogue_goal,
          goal: goal.public_snapshot,
          instruction: instruction && {revision: instruction.revision, text: instruction.purpose}.freeze,
          knowledge_rows: knowledge ? knowledge.rows.map { |row|
            {id: row.id, ref: row.ref, revision: row.revision, text: row.text}.freeze
          }.freeze : [].freeze,
          knowledge_receipt: knowledge&.receipt,
          runtime_status: :unavailable, actual_auto_send_authorized: false,
          actual_spend_authorized: false, origin: :offline}.freeze
      end
    end

    # DIA5c: metadata-only historical replay through the existing owner inbox
    # and journal. Cursors are independent; reading never prepares receipts.
    def read_history(actor:, room:, after_revision:, after_event_id:, after_run_id:)
      with_scope(actor, room) do |current, _peer|
        raise Errors::InvalidSelection unless integer?(after_run_id, 0, MAX_BIGINT)
        inbox = DialogueOwnerNotificationInbox.new.read(actor: actor, room: current,
          after_revision: after_revision, after_event_id: after_event_id, limit: 10)
        runs = AiDialogueSimulation.joins(:ai_dialogue_policy_revision)
          .where(ai_dialogue_policy_revisions: {room_id: current.id, user_id: actor.id})
          .where("ai_dialogue_simulations.id > ?", after_run_id)
          .order("ai_dialogue_simulations.id ASC").limit(11).pluck("ai_dialogue_simulations.id")
        page = runs.first(10)
        journal = DialogueSimulationJournal.new
        summaries = page.map do |id|
          state = journal.read(actor: actor, room: current, id: id)
          {id: state.id, policy_revision: state.policy_revision, state: state.state,
            sequence: state.sequence, stop_reason: state.stop_reason}.freeze
        end
        inbox.merge(simulations: summaries.freeze, next_run_id: page.last || after_run_id,
          more_runs: runs.length > 10, actual_spend_authorized: false,
          runtime_status: :unavailable).freeze
      end
    end

    # Candidate source metadata is not eligibility evidence. No body or
    # attachments are read, and the actual preview rechecks every boundary.
    def simulation_inputs(actor:, room:)
      with_scope(actor, room) do |current, peer|
        policy = DialoguePolicyStore.new.read(actor: actor, room: current)
        validate_editor_membership!(policy, current, actor, peer)
        script = policy.configuration&.script
        consent = if script
          AiDialoguePolicyRevision.find_by!(room: current, user: actor, revision: policy.revision)
            .ai_dialogue_consent_events.order(id: :desc).first
        end
        available = !!(script && consent&.granted?)
        sources = if available
          now = Time.current
          # Apply the canonical exclusive expiry cutoff before LIMIT so
          # expired/future rows cannot crowd out fresh inbound candidates.
          # This list is still metadata only, never a dispatch authorization.
          current.messages.where(user_id: peer.user_id, ai_assisted: false, origin: [nil, "manual"])
            .where("created_at >= ?", [policy.enabled_at, consent.created_at].max)
            .where("created_at > ? AND created_at <= ?", DialogueRuntimeLimits.event_cutoff(policy: policy, now: now), now)
            .order(id: :desc).limit(20).pluck(:id, :created_at, :updated_at).map do |id, created, updated|
              {id: id, created_at: created.utc.iso8601(6), source_version: updated.utc.iso8601(6)}.freeze
            end
        else
          []
        end
        {revision: policy.revision, configured_mode: policy.mode, review_available: available,
          script_sha256: available ? script.sha256 : nil, consent_event_id: available ? consent.id : nil,
          facts: available ? script.definition.fetch("facts") : [].freeze,
          source_candidates: sources.freeze, runtime_status: :unavailable,
          actual_auto_send_authorized: false, actual_spend_authorized: false, origin: :offline}.freeze
      end
    end

    def simulate(actor:, room:, payload:)
      with_scope(actor, room) do |current, peer|
        unless payload.instance_of?(Hash) && payload.keys.sort ==
            %w[confirmed expected_consent_event_id expected_revision expected_script_sha256 facts source_message_id source_version] &&
            payload["confirmed"] == true &&
            integer?(payload["expected_revision"], 1, MAX_INT) &&
            integer?(payload["expected_consent_event_id"], 1, MAX_BIGINT) &&
            integer?(payload["source_message_id"], 1, MAX_BIGINT) &&
            payload["expected_script_sha256"].is_a?(String) &&
            DialogueConfiguration::SHA.match?(payload["expected_script_sha256"]) &&
            payload["source_version"].is_a?(String) && payload["source_version"].bytesize <= 40 &&
            payload["facts"].instance_of?(Hash)
          raise Errors::InvalidSelection
        end
        store = DialoguePolicyStore.new
        policy = store.read(actor: actor, room: current)
        raise DialoguePolicyStore::Conflict unless policy.revision == payload["expected_revision"]
        validate_editor_membership!(policy, current, actor, peer)
        raise Errors::InvalidSelection if policy.off?
        row = AiDialoguePolicyRevision.find_by!(room: current, user: actor, revision: policy.revision)
        grant = row.ai_dialogue_consent_events.order(id: :desc).first
        raise DialoguePolicyStore::Conflict unless grant&.granted? && grant.id == payload["expected_consent_event_id"]
        source = current.messages.where(user_id: peer.user_id, id: payload["source_message_id"])
          .pick(:created_at, :updated_at)
        raise Errors::InvalidSelection unless source && source.first >= grant.created_at
        raise DialoguePolicyStore::Conflict unless source.last.utc.iso8601(6) == payload["source_version"]
        # Canonical gate checks schedule, eligibility, permissions, current
        # dependencies, limits, policy and script digest. Facts stay synthetic.
        result = store.simulate_script(actor: actor, room: current, source_message_id: payload["source_message_id"],
          expected_revision: policy.revision, expected_script_sha256: payload["expected_script_sha256"],
          facts: payload["facts"])
        {revision: policy.revision, status: result.status, step_id: result.step_id,
          fact_id: result.fact_id, question: result.question, reason: result.reason,
          synthetic_facts: true, persisted: false, runtime_status: :unavailable,
          actual_auto_send_authorized: false, actual_spend_authorized: false, origin: :offline}.freeze
      end
    end

    # Read-only controls, separately gated from setup authority. Never
    # derive worker scope from browser input or install a new scope here.
    def read_control(actor:, room:)
      with_scope(actor, room) do |current, peer|
        policy = DialoguePolicyStore.new.read(actor: actor, room: current)
        validate_editor_membership!(policy, current, actor, peer)
        scope, prior = historical_control_scope(actor, current, peer,
          policy.off? ? policy.revision - 1 : policy.revision)
        candidates = []
        resume_configuration = nil
        if scope && !policy.off?
          terminal_runs = AiDialogueSimulationEvent.where(state: DialogueStateMachine::TERMINAL_STATES.map(&:to_s))
            .select(:ai_dialogue_simulation_id)
          ids = AiDialogueSimulation.where(ai_dialogue_policy_revision: prior, consent_event_id: scope.consent_event_id)
            .where.not(id: terminal_runs).order(id: :desc).limit(20).pluck(:id)
          candidates = ids.map do |id|
            run = DialogueSimulationJournal.new.read(actor: actor, room: current, id: id)
            {id: run.id, sequence: run.sequence, state: run.state}.freeze
          end
        elsif scope && policy.off?
          previous = prior.snapshot
          config = previous.configuration
          if config&.script
            resume_configuration = {
              expected_revision: policy.revision, mode: previous.mode,
              goal_revision: previous.goal_revision, max_turns: previous.max_turns,
              max_duration_seconds: previous.max_duration_seconds, max_spend_ticks: previous.max_spend_ticks,
              schedule: {timezone: config.schedule.timezone, windows: config.schedule.windows}.freeze,
              script: config.script.definition, instruction_revision: config.instruction_revision,
              knowledge_receipt: config.knowledge_receipt
            }.freeze
          end
        end
        snapshot(policy, current, actor).merge(stop_available: !policy.off?,
          takeover_candidates: candidates.freeze,
          resume_configuration: resume_configuration,
          historical_scope_available: !scope.nil?).freeze
      end
    end

    def control!(actor:, room:, payload:)
      with_scope(actor, room) do |current, peer|
        raise Errors::InvalidSelection unless payload.instance_of?(Hash)
        store = DialoguePolicyStore.new
        policy = store.read(actor: actor, room: current)
        validate_editor_membership!(policy, current, actor, peer)
        case payload["operation"]
        when "stop"
          unless payload.keys.sort == %w[confirmed expected_revision operation] &&
              payload["confirmed"] == true && integer?(payload["expected_revision"], 1, MAX_INT - 1)
            raise Errors::InvalidSelection
          end
          raise DialoguePolicyStore::Conflict unless policy.revision == payload["expected_revision"] && !policy.off?
          stopped = store.publish!(actor: actor, room: current, expected_revision: policy.revision,
            mode: "off", confirmed: true)
          snapshot(stopped, current, actor)
        when "takeover"
          unless payload.keys.sort == %w[confirmed expected_revision expected_sequence operation run_id] &&
              payload["confirmed"] == true && integer?(payload["expected_revision"], 1, MAX_INT - 1) &&
              integer?(payload["expected_sequence"], 1, 8) && integer?(payload["run_id"], 1, MAX_BIGINT)
            raise Errors::InvalidSelection
          end
          raise DialoguePolicyStore::Conflict unless policy.revision == payload["expected_revision"] && !policy.off?
          scope, prior = historical_control_scope(actor, current, peer, policy.revision)
          raise Errors::Unauthorized unless scope && AiDialogueSimulation.exists?(id: payload["run_id"],
            ai_dialogue_policy_revision: prior, consent_event_id: scope.consent_event_id)
          result = DialogueOfflineControl.new.takeover!(actor: actor, room: current, id: payload["run_id"],
            expected_revision: policy.revision, expected_sequence: payload["expected_sequence"], confirmed: true)
          snapshot(store.read(actor: actor, room: current), current, actor).merge(
            paused_run: {id: result.run.id, sequence: result.run.sequence, state: result.run.state,
              stop_reason: result.run.stop_reason}.freeze).freeze
        when "resume"
          unless payload.keys.sort == %w[configuration operation] && payload["configuration"].instance_of?(Hash)
            raise Errors::InvalidSelection
          end
          attrs = validated_attributes(payload["configuration"], peer)
          raise Errors::InvalidSelection if attrs[:mode] == "off"
          raise DialoguePolicyStore::Conflict unless policy.off? && policy.revision == attrs[:expected_revision]
          scope, prior = historical_control_scope(actor, current, peer, policy.revision - 1)
          raise Errors::Unauthorized unless scope && prior.snapshot.configuration&.script
          resumed = DialogueOfflineControl.new.resume!(actor: actor, room: current,
            expected_off_revision: attrs.delete(:expected_revision), **attrs)
          snapshot(resumed, current, actor)
        else
          raise Errors::InvalidSelection
        end
      end
    end

    def publish!(actor:, room:, payload:)
      with_scope(actor, room) do |current, peer|
        attributes = validated_attributes(payload, peer)
        store = DialoguePolicyStore.new
        previous = store.read(actor: actor, room: current)
        raise DialoguePolicyStore::Conflict unless previous.revision == attributes.fetch(:expected_revision)
        validate_editor_membership!(previous, current, actor, peer)
        # Repeated OFF is a no-op; a previously stopped policy must use the
        # explicit Resume boundary, not generic configuration publication.
        if previous.off? && attributes[:mode] == "off"
          next snapshot(previous, current, actor)
        end
        if previous.off? && previous.revision.positive?
          raise Errors::InvalidSelection, "Explicit resume required."
        end
        published = store.publish!(actor: actor, room: current, **attributes)
        snapshot(published, current, actor)
      end
    end

    # Separate authenticated peer view: no owner-private goal, script,
    # knowledge, instruction text or actor-supplied owner identity.
    def review(actor:, room:)
      with_scope(actor, room, role: :peer) do |current, owner|
        peer_snapshot(latest_owner_policy(current, owner, actor))
      end
    end

    def decide!(actor:, room:, payload:)
      with_scope(actor, room, role: :peer) do |current, owner|
        unless payload.instance_of?(Hash) &&
            payload.keys.all? { |key| key.instance_of?(String) } &&
            payload.keys.sort == %w[confirmed expected_event_id expected_revision granted] &&
            payload["confirmed"] == true && [true, false].include?(payload["granted"]) &&
            integer?(payload["expected_revision"], 1, MAX_INT) &&
            (payload["expected_event_id"].nil? || integer?(payload["expected_event_id"], 1, MAX_BIGINT))
          raise Errors::InvalidSelection
        end
        row = latest_owner_policy(current, owner, actor)
        raise DialoguePolicyStore::Conflict unless row && row.revision == payload["expected_revision"]
        raise Errors::InvalidSelection if row.mode == "off"
        DialoguePolicyStore.new.record_peer_consent!(actor: actor, room: current,
          owner_id: owner.user_id, expected_revision: payload["expected_revision"],
          expected_event_id: payload["expected_event_id"], granted: payload["granted"], confirmed: true)
        peer_snapshot(row)
      end
    end

    private

    def historical_control_scope(actor, room, peer, revision)
      scope = DialogueOfflineScope.current
      return [nil, nil] unless revision.positive? && scope && scope.actor_id == actor.id &&
        scope.room_id == room.id && scope.revision == revision
      prior = AiDialoguePolicyRevision.find_by(room: room, user: actor, revision: revision)
      owner = room.participants.find_by!(user_id: actor.id)
      unless prior && prior.mode != "off" && prior.actor_membership_id == owner.id &&
          prior.peer_id == peer.user_id && prior.peer_membership_id == peer.id &&
          prior.ai_dialogue_consent_events.exists?(id: scope.consent_event_id, granted: true,
            user_id: peer.user_id, membership_id: peer.id)
        return [nil, nil]
      end
      [scope, prior]
    end

    def validate_editor_membership!(policy, room, actor, peer)
      return if policy.off?
      row = AiDialoguePolicyRevision.find_by!(room: room, user: actor, revision: policy.revision)
      owner = room.participants.find_by!(user_id: actor.id)
      unless row.actor_membership_id == owner.id && row.peer_id == peer.user_id &&
          row.peer_membership_id == peer.id
        raise Errors::Unauthorized
      end
    end

    def latest_owner_policy(room, owner, peer)
      row = AiDialoguePolicyRevision.where(room: room, user_id: owner.user_id).order(revision: :desc).first
      if row && row.mode != "off"
        unless row.actor_membership_id == owner.id && row.peer_id == peer.id &&
            row.peer_membership_id == room.participants.find_by!(user_id: peer.id).id
          raise Errors::Unauthorized
        end
      end
      row
    end

    def peer_snapshot(row)
      active = row && row.mode != "off"
      event = row.ai_dialogue_consent_events.order(id: :desc).first if active
      config = row.snapshot.configuration if active
      {configured_mode: row&.mode || "off", revision: row&.revision || 0,
        peer_decision_at_revision: active ? (event.nil? ? :pending : (event.granted? ? :granted : :revoked)) : :not_required,
        expected_event_id: event&.id, review_available: !!active && !config.nil?,
        channel: config && DialogueConfiguration::CHANNEL,
        schedule: config && {timezone: config.schedule.timezone, windows: config.schedule.windows}.freeze,
        max_spend_ticks: active ? row.max_spend_ticks : nil,
        max_turns: active ? row.max_turns : nil,
        max_duration_seconds: active ? row.max_duration_seconds : nil,
        mandatory_escalations: config && DialogueConfiguration::REQUIRED_ESCALATIONS,
        runtime_status: :unavailable, actual_auto_send_authorized: false,
        actual_spend_authorized: false, origin: :offline}.freeze
    end

    def with_scope(actor, room, role: :owner)
      raise Errors::Unauthorized unless Rails.env.test? &&
        actor.is_a?(User) && actor.persisted? &&
        room.is_a?(Room) && room.persisted?
      raw = ENV[ENV_KEY]
      match = FORMAT.match(raw) if raw && raw.valid_encoding? && raw.bytesize <= 75
      ids = match&.captures&.map(&:to_i)
      raise Errors::Unauthorized unless ids && ids[1] == room.id &&
        ((role == :owner && ids[0] == actor.id) || (role == :peer && ids[0] != actor.id))
      ActiveRecord::Base.uncached do
        current = Room.find_by(id: room.id)
        raise Errors::Unauthorized unless current&.direct_message?
        Room.transaction(requires_new: true) do
          current.lock!
          members = current.participants.order(:id).lock.to_a
          owner = members.find { |member| member.user_id == ids[0] && member.id == ids[2] }
          peer = members.find { |member| member.user_id != ids[0] && member.id == ids[3] }
          unless current.direct_message? && members.size == 2 && owner && peer &&
              User.exists?(owner.user_id) && User.exists?(peer.user_id) &&
              actor.id == (role == :owner ? owner.user_id : peer.user_id) &&
              ENV[ENV_KEY] == raw
            raise Errors::Unauthorized
          end
          latest = AiDialoguePolicyRevision.where(room: current, user_id: owner.user_id).order(revision: :desc).first
          raise Errors::Unauthorized if latest&.product_setup?
          yield current, (role == :owner ? peer : owner)
        end
      end
    end

    def validated_attributes(payload, peer)
      unless payload.instance_of?(Hash) && payload.keys.all? { |key| key.instance_of?(String) } &&
          payload["confirmed"] == true &&
          integer?(payload["expected_revision"], 0, MAX_INT - 1) &&
          DialoguePolicy::MODES.include?(payload["mode"])
        raise Errors::InvalidSelection
      end
      attrs = {expected_revision: payload.fetch("expected_revision"), mode: payload.fetch("mode"), confirmed: true}
      required = BASE_KEYS
      if attrs[:mode] == "off"
        raise Errors::InvalidSelection unless payload.keys.sort == required.sort
        return attrs
      end
      required = BASE_KEYS + ACTIVE_KEYS
      unless (required - payload.keys).empty? && (payload.keys - required - OPTIONAL_KEYS).empty?
        raise Errors::InvalidSelection
      end
      bounds = {"max_spend_ticks" => MAX_BIGINT, "max_turns" => MAX_INT,
        "max_duration_seconds" => MAX_INT, "goal_revision" => MAX_INT}
      bounds.each do |key, max|
        raise Errors::InvalidSelection unless integer?(payload[key], 1, max)
        attrs[key.to_sym] = payload.fetch(key)
      end
      schedule = payload["schedule"]
      unless schedule.instance_of?(Hash) && schedule.keys.all? { |key| key.instance_of?(String) } &&
          schedule.keys.sort == %w[timezone windows]
        raise Errors::InvalidSelection
      end
      instruction = payload["instruction_revision"]
      raise Errors::InvalidSelection unless instruction.nil? || integer?(instruction, 1, MAX_INT)
      attrs.merge(allowed_peer_ids: [peer.user_id], channel: DialogueConfiguration::CHANNEL,
        schedule: DialogueSchedule.new(timezone: schedule["timezone"], windows: schedule["windows"]),
        script: payload["script"], instruction_revision: instruction,
        knowledge_receipt: payload["knowledge_receipt"])
    end

    def integer?(value, min, max)
      value.instance_of?(Integer) && value.between?(min, max)
    end

    def snapshot(policy, room, actor)
      decision = :not_required
      unless policy.off?
        row = AiDialoguePolicyRevision.find_by!(room: room, user: actor, revision: policy.revision)
        event = row.ai_dialogue_consent_events.order(id: :desc).first
        decision = event.nil? ? :pending : (event.granted? ? :granted : :revoked)
      end
      {configured_mode: policy.mode, revision: policy.revision,
        max_spend_ticks: policy.max_spend_ticks, max_turns: policy.max_turns,
        max_duration_seconds: policy.max_duration_seconds, goal_revision: policy.goal_revision,
        peer_decision_at_revision: decision,
        explicit_resume_required: policy.off? && policy.revision.positive?,
        runtime_status: :unavailable, actual_auto_send_authorized: false,
        actual_spend_authorized: false, origin: :offline}.freeze
    end
  end
end
