# frozen_string_literal: true

require "digest"
require "json"
require "openssl"

module AiWorkspace
  # DIA1b: append-only configuration and peer opt-in audit. No HTTP caller,
  # job, provider, ledger or Send integration. All checks remain offline.
  class DialoguePolicyStore
    class Conflict < StandardError; end
    class SourceExpired < Errors::InvalidSelection; end
    class SharedGoalRequired < Errors::InvalidSelection; end
    class PersonalGoalRequired < Errors::InvalidSelection; end

    # Configuration-only observation, before any inbound event exists.
    # Deliberately not a readiness score, a source selection or a capability.
    ConfigurationReadiness = Struct.new(:status, :reason, :revision, :mode, keyword_init: true) do
      def runtime_status = :unavailable
      def paid_authorized? = false
      def send_authorized? = false
    end

    def observe_configuration(actor:, room:)
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current_room = authorized_room!(actor, room)
          record = latest(current_room, actor.id)
          config = record&.snapshot || DialoguePolicy.new(actor_id: actor.id, room_id: current_room.id)
          if config.off?
            next configuration_readiness(:off, :policy_off, config)
          end
          reason = policy_dependency_block(record, config, actor, current_room)
          next configuration_readiness(:blocked, reason, config) if reason
          now = Time.current
          if config.enabled_at > now || !config.configuration.schedule.open_at?(now)
            next configuration_readiness(:blocked, :outside_working_hours, config)
          end

          configuration_readiness(:configuration_current, :event_and_runtime_checks_required, config)
        end
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      configuration_readiness(:blocked, :permission_required, nil)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      configuration_readiness(:blocked, :configuration_unavailable, nil)
    end

    # Separate financial observation, so configuration readiness cannot be
    # mistaken for capacity or an execution grant. Re-read under room lock.
    def observe_financial_readiness(actor:, room:)
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current = authorized_room!(actor, room)
          observation = observe_configuration(actor: actor, room: current)
          next observation unless observation.status == :configuration_current

          config = latest(current, actor.id).snapshot
          reason = DialogueRuntimeLimits.new.observe_capacity(policy: config, actor: actor, room: current)
          reason ||= PostgresUsageLedger.new.observe_capacity(actor: actor, room: current)
          if reason
            next configuration_readiness(:blocked, reason, config)
          end

          configuration_readiness(:capacity_observed, :event_and_runtime_checks_required, config)
        end
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      configuration_readiness(:blocked, :permission_required, nil)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      configuration_readiness(:blocked, :usage_unavailable, nil)
    end

    def read(actor:, room:)
      ActiveRecord::Base.uncached do
        current_room = authorized_room!(actor, room)
        row = latest(current_room, actor.id)
        # This is the existing offline read contract, not a product reader.
        raise Errors::Unauthorized if row&.product_setup?
        row&.snapshot || DialoguePolicy.new(actor_id: actor.id, room_id: current_room.id)
      end
    end

    # Product setup is an explicit new publication, never a promotion of
    # an offline or historical revision. A zero expected product revision
    # means no product configuration, not the global revision counter.
    # No HTTP caller or runtime activation is enabled by these methods.
    def publish_product_setup!(**attributes)
      raise Errors::InvalidSelection if (attributes.keys & %i[publication_origin pilot_scope_fingerprint]).any?
      publish_revision!(**attributes, publication_origin: "product_setup")
    end

    # Bounded initial product preset: clarify the request, then hand off.
    # Suggest only; no claim that a goal is met from an unverified fact.
    # The caller reviews explicit limits and the complete eligible knowledge
    # set. Tokens are short-lived opaque proofs, not spend or Send grants.
    PRODUCT_PRESET = DialogueConfiguration::PRODUCT_PRESET
    PILOT_MAX_SECONDS = 300
    PRODUCT_REVIEW_TTL = 10.minutes
    PRODUCT_QUESTIONS = {
      "en" => "What outcome do you need, and which constraints must be respected before any commitment?",
      "ru" => "Какой результат вам нужен и какие ограничения необходимо учесть до согласования обязательств?",
      "es" => "¿Qué resultado necesita y qué restricciones deben respetarse antes de asumir un compromiso?",
      "hy" => "Ի՞նչ արդյունք է անհրաժեշտ և ի՞նչ սահմանափակումներ պետք է հաշվի առնել որևէ պարտավորություն ստանձնելուց առաջ։"
    }.freeze

    def review_product_preset!(actor:, room:, **selection)
      review_preset!(actor: actor, room: room, live: false, selection: selection)
    end

    def apply_product_preset!(actor:, room:, review_token:, confirmed:, **selection)
      apply_preset!(actor: actor, room: room, live: false, review_token: review_token,
        confirmed: confirmed, selection: selection)
    end

    # Live setup is a fresh reviewed revision, never promotion of a preview.
    # No caller can choose a mode, peer, scope or live-origin marker.
    def review_pilot_preset!(actor:, room:, **selection)
      review_preset!(actor: actor, room: room, live: true, selection: selection)
    end

    def apply_pilot_preset!(actor:, room:, review_token:, confirmed:, **selection)
      apply_preset!(actor: actor, room: room, live: true, review_token: review_token,
        confirmed: confirmed, selection: selection)
    end

    private def review_preset!(actor:, room:, live:, selection:)
      raise Errors::InvalidSelection if (selection.keys & %i[check_revision pilot_scope]).any?
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current = authorized_room!(actor, room)
          scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner) if live
          prepared = prepare_product_preset!(actor, current, **selection, pilot_scope: scope)
          signer = live ? pilot_review_signer : product_review_signer
          # Owner review only. The existing signed fingerprint binds the receipt.
          preview = if prepared.fetch(:terms).fetch(:goal_source) == DialogueConfiguration::SHARED_GOAL
            {faq_preview: DialogueLiveFaq.preview(room: current, actor: actor,
              receipt: prepared.fetch(:attributes).fetch(:knowledge_receipt))}
          else
            {}
          end
          product_snapshot(:review, prepared.fetch(:attributes).fetch(:expected_revision),
            **prepared.fetch(:terms), **preview,
            review_token: signer.generate(prepared.fetch(:fingerprint),
              expires_in: PRODUCT_REVIEW_TTL, purpose: PRODUCT_PRESET))
        end
      end
    end

    private def apply_preset!(actor:, room:, live:, review_token:, confirmed:, selection:)
      raise Errors::InvalidSelection if (selection.keys & %i[check_revision pilot_scope]).any?
      raise Errors::InvalidSelection unless confirmed == true && review_token.instance_of?(String) &&
        review_token.bytesize.between?(1, 4096)
      signer = live ? pilot_review_signer : product_review_signer
      reviewed = signer.verified(review_token, purpose: PRODUCT_PRESET)
      raise Errors::InvalidSelection unless reviewed.instance_of?(String) && reviewed.match?(/\A[0-9a-f]{64}\z/)

      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock(requires_new: true) do
          current = authorized_room!(actor, room)
          scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner) if live
          prepared = prepare_product_preset!(actor, current, **selection, pilot_scope: scope)
          raise Conflict unless ActiveSupport::SecurityUtils.secure_compare(reviewed, prepared.fetch(:fingerprint))
          published = publish_revision!(actor: actor, room: current, confirmed: true,
            publication_origin: "product_setup", **prepared.fetch(:attributes))
          # Invalidate a reviewed token on dependency/allowlist changes.
          after_scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner) if live
          after = prepare_product_preset!(actor, current, **selection,
            pilot_scope: after_scope, check_revision: false)
          raise Conflict unless ActiveSupport::SecurityUtils.secure_compare(reviewed, after.fetch(:fingerprint))
          published
        end
      end
    end

    def publish!(**attributes)
      raise Errors::InvalidSelection if (attributes.keys & %i[publication_origin pilot_scope_fingerprint]).any?
      publish_revision!(**attributes, publication_origin: "offline")
    end

    def observe_product_financial_readiness(actor:, room:)
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current = authorized_room!(actor, room)
          row = latest(current, actor.id)
          next configuration_readiness(:blocked, :product_setup_required, nil) unless row&.product_setup?

          observe_financial_readiness(actor: actor, room: current)
        end
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      configuration_readiness(:blocked, :permission_required, nil)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      configuration_readiness(:blocked, :configuration_unavailable, nil)
    end

    # Only the canonical shared purpose is advertised for new product setup.
    # The private personal-goal preview contract remains compatible, but is
    # never a fallback for absent/invalid shared instructions.
    def observe_product_goal(actor:, room:)
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current = authorized_room!(actor, room)
          members = current.participants.order(:id).lock.to_a
          raise Errors::Unauthorized unless members.size == 2 && members.any? { |member| member.user_id == actor.id }
          goal = load_shared_product_goal!(current, actor)
          {status: :configured, source: DialogueConfiguration::SHARED_GOAL, revision: goal.revision}.freeze
        end
      end
    rescue SharedGoalRequired
      {status: :required, source: DialogueConfiguration::SHARED_GOAL, revision: nil}.freeze
    end

    # Read-only product setup reload, distinct from synthetic read. Do not
    # expose historical/nonproduct policy, private source text or a capability.
    # A stale own revision remains visible only as a replacement token.
    def read_product_setup(actor:, room:)
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current = authorized_room!(actor, room)
          row = latest(current, actor.id)
          next product_snapshot(:not_configured, 0) unless row&.product_setup?
          next product_snapshot(:off, row.revision, configured_mode: "off") if row.mode == "off"
          next product_snapshot(:review_required, row.revision) unless current_dependencies?(row, actor, current)

          config = row.snapshot.configuration
          next product_snapshot(:review_required, row.revision) unless config&.script &&
            configuration_current?(config, actor, current)

          product_snapshot(:configured, row.revision, **product_terms(row, config),
            goal_revision: row.goal_revision, instruction_selected: !config.instruction_revision.nil?,
            knowledge_count: config.knowledge_receipt ? config.knowledge_receipt.fetch("ids").size : 0,
            peer_decision: product_peer_decision(row, latest_consent(row)),
            **(config.product_preset ? {preset: config.product_preset, locale: config.product_locale,
              goal_source: config.product_goal_source || "personal_goal"} : {}))
        end
      end
    end

    # The product endpoint derives the owner from the locked DM membership.
    # Review/decision races are rejected by the canonical exact event check.
    def decide_product_peer!(**attributes)
      raise Errors::InvalidSelection if attributes.key?(:live)
      decide_peer_for!(**attributes, live: false)
    end

    def decide_pilot_peer!(**attributes)
      raise Errors::Unauthorized unless Rails.env.production?
      raise Errors::InvalidSelection if attributes.key?(:live)
      decide_peer_for!(**attributes, live: true)
    end

    private def decide_peer_for!(live:, actor:, room:, expected_revision:, expected_event_id:, granted:, confirmed:)
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current = authorized_room!(actor, room)
          members = current.participants.order(:id).lock.to_a
          owner = members.find { |member| member.user_id != actor.id }
          raise Errors::Unauthorized unless members.size == 2 && owner &&
            members.any? { |member| member.user_id == actor.id }
          review = review_product_peer_for!(actor: actor, room: current, live: live)
          raise Conflict unless review[:revision] == expected_revision && review[:expected_event_id] == expected_event_id
          available = granted == true ? review[:grant_available] : review[:withdraw_available]
          raise Errors::ConsentRequired unless available
          record_peer_consent_for!(product: true, live: live, actor: actor, room: current, owner_id: owner.user_id,
            expected_revision: expected_revision, expected_event_id: expected_event_id,
            granted: granted, confirmed: confirmed)
          review_product_peer_for!(actor: actor, room: current, live: live)
        end
      end
    end

    # The actual other member, not a client-supplied owner ID, determines
    # which product revision can be reviewed. Never expose the owner's
    # private goal, script, source identifiers, text, or receipt.
    def review_product_peer(actor:, room:)
      review_product_peer_for!(actor: actor, room: room, live: false)
    end

    def review_pilot_peer(actor:, room:)
      raise Errors::Unauthorized unless Rails.env.production?
      review_product_peer_for!(actor: actor, room: room, live: true)
    end

    private def review_product_peer_for!(actor:, room:, live:)
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current = authorized_room!(actor, room)
          members = current.participants.order(:id).lock.to_a
          owner = members.find { |member| member.user_id != actor.id }
          peer = members.find { |member| member.user_id == actor.id }
          raise Errors::Unauthorized unless members.size == 2 && owner && peer &&
            User.exists?(owner.user_id)
          row = latest(current, owner.user_id)
          next product_snapshot(:not_configured, 0) unless row&.product_setup? && row.mode != "off" && row.pilot_live? == live
          next product_snapshot(:not_configured, 0) unless row.actor_membership_id == owner.id &&
            row.peer_membership_id == peer.id && row.peer_id == actor.id

          event = latest_consent(row)
          decision = product_peer_decision(row, event)
          # Withdrawal remains possible even when the owner's dependencies
          # are no longer current. No stale configuration terms are shown.
          valid = current_dependencies?(row, owner.user, current)
          config = row.snapshot.configuration if valid
          valid = !!(valid && config&.script && configuration_current?(config, owner.user, current))
          if live && valid
            begin
              scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :customer)
              valid = live_policy_scope?(row, scope)
            rescue Errors::Unauthorized
              valid = false
            end
          end
          controls = {peer_decision: decision, expected_event_id: event&.id,
            grant_available: valid && [:pending, :revoked].include?(decision),
            withdraw_available: decision == :granted}
          if valid
            product_snapshot(:configured, row.revision, **product_terms(row, config), **controls)
          else
            product_snapshot(:review_required, row.revision, **controls)
          end
        end
      end
    end

    private def product_peer_decision(row, event)
      return :pending unless event
      return :unavailable unless event.user_id == row.peer_id && event.membership_id == row.peer_membership_id
      event.granted? ? :granted : :revoked
    end

    private def product_terms(row, config)
      {configured_mode: row.mode, channel: DialogueConfiguration::CHANNEL,
        schedule: {timezone: config.schedule.timezone, windows: config.schedule.windows}.freeze,
        max_spend_ticks: row.max_spend_ticks, max_turns: row.max_turns,
        max_duration_seconds: row.max_duration_seconds,
        mandatory_escalations: DialogueConfiguration::REQUIRED_ESCALATIONS}
    end

    private def product_snapshot(status, revision, **fields)
      {status: status, revision: revision, runtime_status: :unavailable,
        activation_available: false, paid_authorized: false, send_authorized: false}.merge(fields).freeze
    end

    private def publish_revision!(publication_origin:, actor:, room:, expected_revision:, mode:, confirmed:,
        allowed_peer_ids: [], max_spend_ticks: nil, max_turns: nil,
        max_duration_seconds: nil, goal_revision: nil, schedule: nil,
        channel: nil, instruction_revision: nil, knowledge_receipt: nil, script: nil,
        product_preset: nil, product_locale: nil, product_goal_source: nil, pilot_scope_fingerprint: nil)
      raise Errors::InvalidSelection unless confirmed == true &&
        expected_revision.instance_of?(Integer) && expected_revision >= 0

      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current_room = authorized_room!(actor, room)
          current = latest(current_room, actor.id)
          product = publication_origin == "product_setup"
          live = !pilot_scope_fingerprint.nil?
          if live
            scope = DialoguePilotScope.authorize!(actor: actor, room: current_room, role: :owner)
            raise Errors::InvalidSelection unless product && mode == "auto_limited" &&
              scope.fingerprint == pilot_scope_fingerprint && product_goal_source == DialogueConfiguration::SHARED_GOAL &&
              allowed_peer_ids == [scope.customer_id] && valid_pilot_limits?(max_spend_ticks, max_turns, max_duration_seconds)
          end
          raise Errors::Unauthorized if current&.pilot_live? && !live
          if product_preset || product_locale || product_goal_source
            raise Errors::InvalidSelection unless product && mode == (live ? "auto_limited" : "suggest") &&
              product_preset == PRODUCT_PRESET && PRODUCT_QUESTIONS.key?(product_locale)
          end
          if product_goal_source
            raise Errors::InvalidSelection unless product_goal_source == DialogueConfiguration::SHARED_GOAL &&
              goal_revision == instruction_revision
          end
          raise Errors::Unauthorized if !product && current&.product_setup?
          visible_revision = product && !current&.product_setup? ? 0 : (current&.revision || 0)
          raise Conflict unless visible_revision == expected_revision
          attributes = {room: current_room, user: actor, revision: (current&.revision || 0) + 1,
            mode: mode, publication_origin: publication_origin}
          config = DialoguePolicy.new(actor_id: actor.id, room_id: current_room.id,
            revision: attributes[:revision], mode: mode, enabled_at: Time.current,
            allowed_peer_ids: allowed_peer_ids, max_spend_ticks: max_spend_ticks,
            max_turns: max_turns, max_duration_seconds: max_duration_seconds,
            goal_revision: goal_revision)
          unless config.off?
            membership = exact_membership!(current_room, actor.id, config.allowed_peer_ids)
            personal = PersonalEnablement.authorize!(actor: actor)
            RoomContextAccess.new.authorize!(room: current_room, actor: actor)
            unless product_goal_source == DialogueConfiguration::SHARED_GOAL
              raise Errors::InvalidSelection unless goal_current?(current_room, actor.id, goal_revision)
            end
            configuration = build_configuration!(current_room, actor, schedule: schedule,
              channel: channel, instruction_revision: instruction_revision, knowledge_receipt: knowledge_receipt, script: script,
              product_preset: product_preset, product_locale: product_locale, product_goal_source: product_goal_source,
              pilot_scope_fingerprint: pilot_scope_fingerprint)
            attributes[:configuration] = configuration.to_storage
            attributes.merge!(actor_membership_id: membership.fetch(actor.id),
              peer_membership_id: membership.fetch(config.allowed_peer_ids.first),
              peer_id: config.allowed_peer_ids.first, enabled_at: config.enabled_at,
              max_spend_ticks: config.max_spend_ticks, max_turns: config.max_turns,
              max_duration_seconds: config.max_duration_seconds, goal_revision: config.goal_revision,
              personal_revision: personal.revision, context_fingerprint: context_fingerprint(current_room))
          end
          AiDialoguePolicyRevision.create!(attributes).snapshot
        end
      end
    end

    # Only the actual peer can record a decision for the current owner's
    # exact revision. A revoke does not require AI readiness.
    def record_peer_consent!(**attributes)
      raise Errors::InvalidSelection if (attributes.keys & %i[product live]).any?
      record_peer_consent_for!(**attributes, product: false, live: false)
    end

    def record_product_peer_consent!(**attributes)
      raise Errors::InvalidSelection if (attributes.keys & %i[product live]).any?
      record_peer_consent_for!(**attributes, product: true, live: false)
    end

    def record_pilot_peer_consent!(**attributes)
      raise Errors::InvalidSelection if (attributes.keys & %i[product live]).any?
      record_peer_consent_for!(**attributes, product: true, live: true)
    end

    private def record_peer_consent_for!(product:, live:, actor:, room:, owner_id:, expected_revision:,
        expected_event_id:, granted:, confirmed:)
      unless confirmed == true && [true, false].include?(granted) &&
          owner_id.instance_of?(Integer) && owner_id != actor&.id &&
          expected_revision.instance_of?(Integer) && expected_revision.positive? &&
          (expected_event_id.nil? || (expected_event_id.instance_of?(Integer) && expected_event_id.positive?))
        raise Errors::InvalidSelection
      end

      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current_room = authorized_room!(actor, room)
          record = latest(current_room, owner_id)
          raise Conflict unless record && record.revision == expected_revision
          raise Errors::Unauthorized unless record.product_setup? == product && record.pilot_live? == live
          if live
            raise Errors::Unauthorized unless Rails.env.production?
            # Revocation remains available even after kill switch/scope drift.
            if granted
              scope = DialoguePilotScope.authorize!(actor: actor, room: current_room, role: :customer)
              raise Errors::Unauthorized unless live_policy_scope?(record, scope)
            end
          end
          unless record.mode != "off" && record.peer_id == actor.id
            raise Errors::Unauthorized
          end
          membership = exact_membership!(current_room, owner_id, [actor.id])
          raise Errors::Unauthorized unless membership.fetch(actor.id) == record.peer_membership_id &&
            membership.fetch(owner_id) == record.actor_membership_id
          event = latest_consent(record)
          raise Conflict unless event&.id == expected_event_id
          if granted
            owner = User.find_by(id: owner_id)
            raise Errors::ConsentRequired unless owner && current_dependencies?(record, owner, current_room) &&
              record.configuration && record.snapshot.configuration.script &&
              configuration_current?(record.snapshot.configuration, owner, current_room)
          end
          AiDialogueConsentEvent.create!(ai_dialogue_policy_revision: record, user: actor,
            membership_id: membership.fetch(actor.id), granted: granted).id
        end
      end
    end

    # C2-READY-04a: read-only observation of ONE actual inbound event under
    # the explicitly published shared-goal product preset. This is not
    # intake, activation, a durable receipt, a reservation or a retry permit.
    # In particular the existing offline journal/worker stays inaccessible.
    # Every future transactional intake/claim must rederive these checks
    # under its writer locks; do not accept this result as a credential.
    ProductInboundObservation = Struct.new(:status, :reason, :revision,
      :source_message_id, :source_version, :consent_event_id, :activation_event_id, keyword_init: true) do
      def runtime_status = :unavailable
      def activation_available? = false
      def paid_authorized? = false
      def send_authorized? = false
    end

    def observe_product_inbound(actor:, room:, source_message_id:, expected_revision:)
      observe_product_inbound_with_hold(actor: actor, room: room, source_message_id: source_message_id,
        expected_revision: expected_revision, claimed_run: nil)
    end

    private def observe_product_inbound_with_hold(actor:, room:, source_message_id:, expected_revision:, claimed_run:, intent: false, live: false, settled: false)
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current = authorized_room!(actor, room)
          row = latest(current, actor.id)
          next product_inbound_block(:product_setup_required) unless row&.product_setup? && row.pilot_live? == live
          next product_inbound_block(:stale_policy) unless expected_revision.instance_of?(Integer) &&
            expected_revision == row.revision
          next product_inbound_block(:policy_off) if row.mode == "off"
          config = row.snapshot
          # Do not promote a historical/private-goal preview or the generic
          # product publication API's other modes into this first preset.
          unless (live ? pilot_intake_policy?(config) : product_intake_policy?(config))
            next product_inbound_block(:product_preset_required)
          end
          if live
            scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
            next product_inbound_block(:pilot_scope_changed) unless live_policy_scope?(row, scope)
          end
          reason = policy_dependency_block(row, config, actor, current)
          next product_inbound_block(reason) if reason
          eligibility = DialogueEligibility.new.check(policy: config, actor: actor, room: current,
            source_message_id: source_message_id, expected_revision: expected_revision)
          next product_inbound_block(eligibility.reason) unless eligibility.status == :dry_run_candidate
          event = latest_consent(row)
          source = current.messages.select(:id, :created_at, :updated_at, :user_id, :ai_assisted, :origin)
            .find_by(id: source_message_id)
          # Never admit pre-grant messages, including messages between a
          # withdrawal and a new grant on the same policy revision.
          unless event&.granted? && event.user_id == row.peer_id && event.membership_id == row.peer_membership_id
            next product_inbound_block(:automation_consent_required)
          end
          unless source && source.user_id == row.peer_id && !source.ai_assisted? &&
              [nil, "manual"].include?(source.origin)
            next product_inbound_block(:invalid_event)
          end
          next product_inbound_block(:event_before_consent) if source.created_at < event.created_at ||
            (live && source.created_at == event.created_at)
          # A human owner reply invalidates live admission even if an
          # activation pause has not been observed yet.
          if live && current.messages.where(user_id: actor.id).where("created_at >= ?", source.created_at).exists?
            next product_inbound_block(:human_takeover)
          end
          reason = if claimed_run
            if claimed_run.ai_dialogue_policy_revision_id != row.id ||
                claimed_run.source_message_id != source.id ||
                claimed_run.source_version != source.updated_at.utc.iso8601(6) ||
                claimed_run.consent_event_id != event.id
              :claim_changed
            else
              ledger = PostgresUsageLedger.new
              if live
                if settled
                  ledger.observe_live_pilot_settled_capacity(actor: actor, room: current, policy: row, run: claimed_run)
                elsif intent
                  ledger.observe_live_pilot_intent_capacity(actor: actor, room: current, policy: row, run: claimed_run)
                else
                  ledger.observe_live_pilot_hold_capacity(actor: actor, room: current, policy: row, run: claimed_run)
                end
              elsif intent
                # Conservative takeover: owner message at or after source.
                # Never release the uncertain allocation.
                if current.messages.where(user_id: actor.id).where("created_at >= ?", source.created_at).exists?
                  :human_takeover
                else
                  ledger.observe_product_test_intent_capacity(actor: actor, room: current, policy: row, run: claimed_run)
                end
              else
                ledger.observe_product_test_hold_capacity(actor: actor, room: current, policy: row, run: claimed_run)
              end
            end
          else
            DialogueRuntimeLimits.new.blocked_reason(policy: config, actor: actor, room: current,
              source_message_id: source.id) || PostgresUsageLedger.new.observe_capacity(actor: actor, room: current)
          end
          next product_inbound_block(reason) if reason
          # Source edits are versioned, not silently treated as the original
          # text. This observational identity cannot authorize future reads
          # or execution; the actual intake must pin and revalidate it.
          ProductInboundObservation.new(status: :event_observed, reason: :runtime_unavailable,
            revision: row.revision, source_message_id: source.id,
            source_version: source.updated_at.utc.iso8601(6).freeze, consent_event_id: event.id).freeze
        end
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      product_inbound_block(:permission_required)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      product_inbound_block(:usage_unavailable)
    end

    private def product_inbound_block(reason)
      ProductInboundObservation.new(status: :blocked, reason: reason).freeze
    end

    # C2-READY-04b.1: owner authorization for future durable intake ONLY.
    # A distinct append-only event is necessary: neither setup publication
    # nor peer agreement is the owner's activation decision. This server
    # contract separates preview from scoped live intake; it has no
    # provider/dispatch call site or paid/Send authority.
    IntakeActivationObservation = Struct.new(:status, :reason, :revision,
      :activation_event_id, :consent_event_id, keyword_init: true) do
      def runtime_status = :unavailable
      def paid_authorized? = false
      def send_authorized? = false
    end

    def set_product_intake_activation!(**attributes)
      raise Errors::InvalidSelection if attributes.key?(:live)
      set_intake_activation_for!(**attributes, live: false)
    end

    def set_pilot_intake_activation!(**attributes)
      raise Errors::InvalidSelection if attributes.key?(:live)
      set_intake_activation_for!(**attributes, live: true)
    end

    private def set_intake_activation_for!(actor:, room:, expected_revision:,
        expected_consent_event_id:, expected_activation_event_id:, enabled:, confirmed:, live:)
      raise Errors::Unauthorized unless (live ? Rails.env.production? : product_intake_preview?)
      unless confirmed.equal?(true) && [true, false].include?(enabled) &&
          valid_intake_id?(expected_revision) && valid_intake_id?(expected_consent_event_id) &&
          (expected_activation_event_id.nil? || valid_intake_id?(expected_activation_event_id))
        raise Errors::InvalidSelection
      end
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock(requires_new: true) do
          current = authorized_room!(actor, room)
          row = latest(current, actor.id)
          raise Conflict unless row&.product_setup? && row.revision == expected_revision && row.pilot_live? == live
          raise Errors::InvalidSelection unless (live ? pilot_intake_policy?(row.snapshot) : product_intake_policy?(row.snapshot))
          previous = latest_intake_activation(row)
          raise Conflict unless previous&.id == expected_activation_event_id
          if enabled
            if live
              scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
              raise Errors::Unauthorized unless live_policy_scope?(row, scope)
            end
            reason = policy_dependency_block(row, row.snapshot, actor, current)
            raise Errors::ConsentRequired if reason
            grant = latest_consent(row)
            raise Conflict unless grant&.id == expected_consent_event_id
            # Duplicate/replayed enable never creates a second authority.
            raise Conflict if previous&.enabled? && previous.consent_event_id == grant.id
          else
            # Fail closed even after goal/context/peer consent changes:
            # the owner can pause an already armed revision using its exact
            # prior activation identity, without requesting new consent.
            raise Conflict unless previous&.enabled? &&
              previous.consent_event_id == expected_consent_event_id
          end
          event = AiDialogueIntakeActivationEvent.create!(ai_dialogue_policy_revision: row,
            consent_event_id: expected_consent_event_id, enabled: enabled)
          if enabled
            # Some dependency writers do not yet use the room lock. This
            # second observation is not a future atomic execution permit.
            raise Conflict unless latest_consent(row)&.id == expected_consent_event_id &&
              policy_dependency_block(row, row.snapshot, actor, current).nil?
            if live
              scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
              raise Conflict unless live_policy_scope?(row, scope)
            end
          end
          event.id
        end
      end
    end

    def observe_product_intake_activation(actor:, room:)
      observe_intake_activation_for(actor: actor, room: room, live: false)
    end

    def observe_pilot_intake_activation(actor:, room:)
      observe_intake_activation_for(actor: actor, room: room, live: true)
    end

    private def observe_intake_activation_for(actor:, room:, live:)
      return intake_activation_result(:blocked, :runtime_unavailable) unless (live ? Rails.env.production? : product_intake_preview?)
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current = authorized_room!(actor, room)
          row = latest(current, actor.id)
          next intake_activation_result(:blocked, :product_setup_required) unless row&.product_setup? && row.pilot_live? == live
          matching_mode = live ? pilot_intake_policy?(row.snapshot) : product_intake_policy?(row.snapshot)
          next intake_activation_result(:blocked, :product_preset_required) unless matching_mode
          if live
            scope = DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
            next intake_activation_result(:blocked, :pilot_scope_changed) unless live_policy_scope?(row, scope)
          end
          event = latest_intake_activation(row)
          next intake_activation_result(:not_armed, :owner_activation_required, row) unless event
          next intake_activation_result(:paused, :owner_paused, row, event) unless event.enabled?
          reason = policy_dependency_block(row, row.snapshot, actor, current)
          reason ||= :activation_consent_changed unless latest_consent(row)&.id == event.consent_event_id
          next intake_activation_result(:stale, reason, row, event) if reason
          intake_activation_result(:armed, :intake_only_runtime_unavailable, row, event)
        end
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      intake_activation_result(:blocked, :permission_required)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      intake_activation_result(:blocked, :configuration_unavailable)
    end

    # Revalidate the exact armed activation AND current inbound observation.
    # No pre-activation history, including events between pause and resume.
    # Still observational; the next transactional intake must own all writer
    # locks and rederive it, never accept a caller-supplied result as authority.
    def observe_armed_product_inbound(actor:, room:, source_message_id:,
        expected_revision:, expected_activation_event_id:)
      observe_armed_product_inbound_with_hold(actor: actor, room: room, source_message_id: source_message_id,
        expected_revision: expected_revision, expected_activation_event_id: expected_activation_event_id,
        claimed_run: nil)
    end

    # Production intake remains metadata-only; it cannot use test holds.
    def observe_pilot_armed_inbound(actor:, room:, source_message_id:, expected_revision:, expected_activation_event_id:)
      observe_armed_product_inbound_with_hold(actor: actor, room: room, source_message_id: source_message_id,
        expected_revision: expected_revision, expected_activation_event_id: expected_activation_event_id,
        claimed_run: nil, live: true)
    end

    # Live attributed observation independently rederives ownership and
    # exact persisted hold; never uses test rehearsal or waives capacity.
    def observe_pilot_claimed_inbound(actor:, room:, run_id:)
      observe_pilot_attributed_inbound(actor: actor, room: room, run_id: run_id, intent: false)
    end

    def observe_pilot_intended_inbound(actor:, room:, run_id:)
      observe_pilot_attributed_inbound(actor: actor, room: room, run_id: run_id, intent: true)
    end

    # Reuse all inbound, consent, takeover and activation checks after
    # accounting. This is not a second intake, generation or Send permit.
    def observe_pilot_settled_inbound(actor:, room:, run_id:)
      observe_pilot_attributed_inbound(actor: actor, room: room, run_id: run_id, intent: false, settled: true)
    end

    private def observe_pilot_attributed_inbound(actor:, room:, run_id:, intent:, settled: false)
      return product_inbound_block(:runtime_unavailable) unless Rails.env.production?
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current = authorized_room!(actor, room)
          DialoguePilotScope.authorize!(actor: actor, room: current, role: :owner)
          run = AiDialogueSimulation.joins(:ai_dialogue_policy_revision)
            .where(ai_dialogue_policy_revisions: {room_id: current.id, user_id: actor.id, publication_origin: "product_setup"})
            .find_by(id: run_id)
          next product_inbound_block(:claim_changed) unless run&.activation_event_id &&
            run.ai_dialogue_policy_revision.pilot_live?
          observe_armed_product_inbound_with_hold(actor: actor, room: current, source_message_id: run.source_message_id,
            expected_revision: run.ai_dialogue_policy_revision.revision,
            expected_activation_event_id: run.activation_event_id, claimed_run: run, live: true, intent: intent, settled: settled)
        end
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      product_inbound_block(:permission_required)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      product_inbound_block(:usage_unavailable)
    end

    # Separate test-only path: ordinary callers cannot waive capacity.
    def observe_claimed_product_inbound(actor:, room:, run_id:)
      observe_attributed_product_inbound(actor: actor, room: room, run_id: run_id, intent: false)
    end

    def observe_intended_product_inbound(actor:, room:, run_id:)
      observe_attributed_product_inbound(actor: actor, room: room, run_id: run_id, intent: true)
    end

    private def observe_attributed_product_inbound(actor:, room:, run_id:, intent:)
      return product_inbound_block(:runtime_unavailable) unless DialogueProductClaimObservation.test_database?
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current = authorized_room!(actor, room)
          run = AiDialogueSimulation.joins(:ai_dialogue_policy_revision)
            .where(ai_dialogue_policy_revisions: {room_id: current.id, user_id: actor.id, publication_origin: "product_setup"})
            .find_by(id: run_id)
          next product_inbound_block(:claim_changed) unless run&.activation_event_id
          observe_armed_product_inbound_with_hold(actor: actor, room: current, source_message_id: run.source_message_id,
            expected_revision: run.ai_dialogue_policy_revision.revision,
            expected_activation_event_id: run.activation_event_id, claimed_run: run, intent: intent)
        end
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      product_inbound_block(:permission_required)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      product_inbound_block(:usage_unavailable)
    end

    private def observe_armed_product_inbound_with_hold(actor:, room:, source_message_id:,
        expected_revision:, expected_activation_event_id:, claimed_run:, intent: false, live: false, settled: false)
      return product_inbound_block(:runtime_unavailable) unless (live ? Rails.env.production? : product_intake_preview?)
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current = authorized_room!(actor, room)
          activation = observe_intake_activation_for(actor: actor, room: current, live: live)
          next product_inbound_block(activation.reason) unless activation.status == :armed
          unless expected_revision.eql?(activation.revision) &&
              expected_activation_event_id.eql?(activation.activation_event_id)
            next product_inbound_block(:stale_activation)
          end
          observation = if claimed_run
            observe_product_inbound_with_hold(actor: actor, room: current,
              source_message_id: source_message_id, expected_revision: expected_revision, claimed_run: claimed_run, intent: intent, live: live, settled: settled)
          else
            observe_product_inbound_with_hold(actor: actor, room: current,
              source_message_id: source_message_id, expected_revision: expected_revision, claimed_run: nil, live: live)
          end
          next observation unless observation.status == :event_observed
          unless observation.consent_event_id == activation.consent_event_id
            next product_inbound_block(:activation_consent_changed)
          end
          created = current.messages.where(id: source_message_id).pick(:created_at)
          armed_at = AiDialogueIntakeActivationEvent.where(id: activation.activation_event_id).pick(:created_at)
          next product_inbound_block(:event_before_activation) unless created && armed_at &&
            (live ? created > armed_at : created >= armed_at)
          ProductInboundObservation.new(**observation.to_h.merge(
            activation_event_id: activation.activation_event_id)).freeze
        end
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      product_inbound_block(:permission_required)
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::StatementInvalid
      product_inbound_block(:usage_unavailable)
    end

    private def product_intake_policy?(config)
      config.mode == "suggest" &&
        config.configuration&.product_preset == PRODUCT_PRESET &&
        config.configuration.product_goal_source == DialogueConfiguration::SHARED_GOAL &&
        config.configuration.pilot_scope_fingerprint.nil?
    end

    private def pilot_intake_policy?(config)
      config.mode == "auto_limited" &&
        config.configuration&.product_preset == PRODUCT_PRESET &&
        config.configuration.product_goal_source == DialogueConfiguration::SHARED_GOAL &&
        config.configuration.pilot_scope_fingerprint.present? &&
        valid_pilot_limits?(config.max_spend_ticks, config.max_turns, config.max_duration_seconds)
    end

    private def product_intake_preview?
      Rails.env.test? || Rails.env.development?
    end

    private def valid_intake_id?(value)
      value.instance_of?(Integer) && value.positive? && value <= 9_007_199_254_740_991
    end

    private def latest_intake_activation(row)
      AiDialogueIntakeActivationEvent.where(ai_dialogue_policy_revision: row).order(id: :desc).first
    end

    private def intake_activation_result(status, reason, row = nil, event = nil)
      IntakeActivationObservation.new(status: status, reason: reason, revision: row&.revision,
        activation_event_id: event&.id, consent_event_id: event&.consent_event_id).freeze
    end

    # Persisted offline eligibility remains a separate entry point; product
    # rows cannot enter the synthetic journal/worker through this API.
    def check_current(actor:, room:, source_message_id:, expected_revision:)
      with_current_candidate(actor: actor, room: room, source_message_id: source_message_id,
        expected_revision: expected_revision) do |candidate, config, current_room|
        reason = DialogueRuntimeLimits.new.blocked_reason(policy: config, actor: actor,
          room: current_room, source_message_id: candidate.message_id)
        reason ? blocked(reason, config.revision) : candidate
      end
    end

    # A post-claim observation must not ask for a second reservation.
    # This result deliberately cannot equal the pre-reservation candidate.
    # Test only: no authority to dispatch, settle, retry or send.
    def observe_claim_dependencies(actor:, room:, source_message_id:, expected_revision:)
      return blocked(:offline_scope_required, nil) unless Rails.env.test?
      with_current_candidate(actor: actor, room: room, source_message_id: source_message_id,
        expected_revision: expected_revision) do |candidate, config, _current_room|
        DialogueEligibility::Decision.new(status: :observed, reason: :dependencies_current,
          policy_revision: config.revision, message_id: candidate.message_id).freeze
      end
    end

    private def with_current_candidate(actor:, room:, source_message_id:, expected_revision:)
      ActiveRecord::Base.uncached do
        current_room = authorized_room!(actor, room)
        record = latest(current_room, actor.id)
        # Product setup may not enter the existing synthetic execution path.
        return blocked(:product_runtime_unavailable, nil) if record&.product_setup?
        revision = record&.revision || 0
        return blocked(:stale_policy, revision) unless expected_revision.eql?(revision)
        config = record&.snapshot || DialoguePolicy.new(actor_id: actor.id, room_id: current_room.id)
        if record && !config.off?
          reason = policy_dependency_block(record, config, actor, current_room)
          return blocked(reason, revision) if reason
        end
        candidate = DialogueEligibility.new.check(policy: config, actor: actor, room: current_room,
          source_message_id: source_message_id, expected_revision: expected_revision)
        return candidate unless candidate.status == :dry_run_candidate

        yield candidate, config, current_room
      end
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      blocked(:permission_required, nil)
    end

    # Synthetic offline preview only, bound to the current persisted revision.
    # No client facts become evidence and no message body is used as input.
    def simulate_script(actor:, room:, source_message_id:, expected_revision:, expected_script_sha256:, facts:)
      ActiveRecord::Base.uncached do
        authorized_room!(actor, room).with_lock do
          current_room = authorized_room!(actor, room)
          decision = check_current(actor: actor, room: current_room, source_message_id: source_message_id,
            expected_revision: expected_revision)
          # Expose only this actionable, canonical denial to the scoped
          # synthetic preview. Other permission/limit errors stay generic.
          if decision.reason == :event_expired
            record = latest(current_room, actor.id)
            raise Conflict unless record&.revision == expected_revision
            script = record.snapshot.configuration&.script
            raise Errors::InvalidSelection unless script && expected_script_sha256 == script.sha256
            raise SourceExpired
          end
          raise Errors::InvalidSelection unless decision.status == :dry_run_candidate
          record = latest(current_room, actor.id)
          raise Conflict unless record&.revision == expected_revision
          script = record.snapshot.configuration&.script
          raise Errors::InvalidSelection unless script && expected_script_sha256 == script.sha256
          script.evaluate(facts: facts)
        end
      end
    end

    private

    def product_review_signer
      Rails.application.message_verifier("ai-workspace/dialogue-product-setup/v1")
    end

    def pilot_review_signer
      Rails.application.message_verifier("ai-workspace/dialogue-live-pilot-setup/v1")
    end

    def valid_pilot_limits?(spend, turns, duration)
      spend.instance_of?(Integer) && spend.between?(PostgresUsageLedger::REQUEST_TICKS, PostgresUsageLedger::USER_MONTHLY_TICKS) &&
        turns.instance_of?(Integer) && turns.between?(1, spend / PostgresUsageLedger::REQUEST_TICKS) &&
        duration.instance_of?(Integer) && duration.between?(1, PILOT_MAX_SECONDS)
    end

    def live_policy_scope?(record, scope)
      record.pilot_live? && record.mode == "auto_limited" &&
        [record.room_id, record.user_id, record.peer_id] == [scope.room_id, scope.owner_id, scope.customer_id] &&
        record.snapshot.configuration&.pilot_scope_fingerprint == scope.fingerprint
    end

    def prepare_product_preset!(actor, room, expected_revision:, preset:, locale:,
        max_spend_ticks:, max_turns:, max_duration_seconds:, schedule:, use_instruction:,
        goal_source: nil, check_revision: true, pilot_scope: nil)
      raise Errors::InvalidSelection unless goal_source.nil? ||
        (goal_source == DialogueConfiguration::SHARED_GOAL && use_instruction == true)
      raise Errors::InvalidSelection unless preset == PRODUCT_PRESET && PRODUCT_QUESTIONS.key?(locale) &&
        expected_revision.instance_of?(Integer) && expected_revision.between?(0, 2_147_483_646) &&
        max_spend_ticks.instance_of?(Integer) && max_spend_ticks.between?(1, 9_223_372_036_854_775_807) &&
        [max_turns, max_duration_seconds].all? { |n| n.instance_of?(Integer) && n.between?(1, 2_147_483_647) } &&
        schedule.instance_of?(DialogueSchedule) && [true, false].include?(use_instruction)
      row = latest(room, actor.id)
      if pilot_scope
        raise Errors::InvalidSelection unless goal_source == DialogueConfiguration::SHARED_GOAL &&
          valid_pilot_limits?(max_spend_ticks, max_turns, max_duration_seconds)
      else
        raise Errors::Unauthorized if row&.pilot_live?
      end
      if check_revision && expected_revision != (row&.product_setup? ? row.revision : 0)
        raise Conflict
      end
      members = room.participants.order(:id).lock.to_a
      peer = members.find { |member| member.user_id != actor.id }
      raise Errors::Unauthorized unless members.size == 2 && peer && members.any? { |member| member.user_id == actor.id } &&
        User.exists?(peer.user_id)
      personal = PersonalEnablement.authorize!(actor: actor)
      RoomContextAccess.new.authorize!(room: room, actor: actor)
      if goal_source == DialogueConfiguration::SHARED_GOAL
        goal = instruction = load_shared_product_goal!(room, actor)
        goal_identity = [goal_source, goal.revision, goal.sha256]
      else
        goal = AiConversationGoal.find_by(room: room, user: actor, active: true)
        raise PersonalGoalRequired unless goal
        goal_identity = goal.id
        instruction = RoomInstructionGoal.load!(room: room, actor: actor) if use_instruction
      end
      knowledge = KnowledgeAssets.new.discover_product_setup!(room: room, actor: actor)
      question = PRODUCT_QUESTIONS.fetch(locale)
      script = product_preset_script(locale)
      mode = pilot_scope ? "auto_limited" : "suggest"
      raise Errors::Unauthorized if pilot_scope && peer.user_id != pilot_scope.customer_id
      attributes = {expected_revision: expected_revision, mode: mode, allowed_peer_ids: [peer.user_id],
        max_spend_ticks: max_spend_ticks, max_turns: max_turns, max_duration_seconds: max_duration_seconds,
        goal_revision: goal.revision, schedule: schedule, channel: DialogueConfiguration::CHANNEL,
        instruction_revision: instruction&.revision, knowledge_receipt: knowledge.fetch(:receipt),
        script: script.definition, product_preset: PRODUCT_PRESET, product_locale: locale,
        product_goal_source: goal_source}
      attributes[:pilot_scope_fingerprint] = pilot_scope.fingerprint if pilot_scope
      terms = {preset: PRODUCT_PRESET, locale: locale, configured_mode: mode,
        max_spend_ticks: max_spend_ticks, max_turns: max_turns, max_duration_seconds: max_duration_seconds,
        schedule: {timezone: schedule.timezone, windows: schedule.windows}.freeze,
        goal_revision: goal.revision, goal: goal.public_snapshot.freeze, question: question,
        goal_source: goal_source || "personal_goal",
        instruction_selected: use_instruction, knowledge_count: knowledge.fetch(:knowledge_count),
        mandatory_escalations: DialogueConfiguration::REQUIRED_ESCALATIONS}.freeze
      fingerprint = OpenSSL::HMAC.hexdigest("SHA256",
        Rails.application.key_generator.generate_key("dialogue-product-setup-review-v1", 32),
        JSON.generate([actor.id, room.id, expected_revision, PRODUCT_PRESET, locale,
          members.map { |member| [member.id, member.user_id, member.created_at.utc.iso8601(6)] },
          personal.revision, context_fingerprint(room), goal_identity, goal.public_snapshot,
          instruction && [instruction.revision, instruction.sha256], knowledge.fetch(:receipt),
          max_spend_ticks, max_turns, max_duration_seconds, schedule.timezone, schedule.windows, script.sha256]))
      # Separate signed domain and bind the exact operator scope epoch.
      if pilot_scope
        fingerprint = Digest::SHA256.hexdigest(JSON.generate([fingerprint, pilot_scope.fingerprint, mode]))
      end
      {attributes: attributes, terms: terms, fingerprint: fingerprint}.freeze
    end

    def load_shared_product_goal!(room, actor)
      RoomInstructionGoal.load!(room: room, actor: actor)
    rescue Errors::InvalidSelection
      raise SharedGoalRequired
    end

    def product_preset_script(locale)
      question = PRODUCT_QUESTIONS.fetch(locale)
      DialogueScript.new({"version" => 1, "entry" => "clarify", "facts" => ["request_clarified"],
        "steps" => [
          {"id" => "clarify", "kind" => "ask", "fact" => "request_clarified", "question" => question, "next" => "handoff"},
          {"id" => "handoff", "kind" => "handoff", "reason" => "human_takeover"}
        ]})
    end

    def configuration_readiness(status, reason, config)
      ConfigurationReadiness.new(status: status, reason: reason,
        revision: config&.revision, mode: config&.mode).freeze
    end

    # One dependency gate shared by current configuration observation and
    # event-specific execution preflight. Keep ordering and fail-closed
    # semantics identical; source eligibility and ledger checks remain in
    # check_current, never inferred from the observation.
    def policy_dependency_block(record, config, actor, room)
      return :policy_dependencies_changed unless current_dependencies?(record, actor, room)
      return :configuration_required unless config.configuration
      return :script_required unless config.configuration.script
      event = latest_consent(record)
      unless event&.granted? && event.user_id == record.peer_id &&
          event.membership_id == record.peer_membership_id
        return :automation_consent_required
      end
      return :configuration_dependencies_changed unless configuration_current?(config.configuration, actor, room)

      nil
    end

    def authorized_room!(actor, room)
      unless actor.is_a?(User) && actor.persisted? && User.exists?(actor.id) &&
          room.is_a?(Room) && room.persisted?
        raise Errors::Unauthorized
      end
      current = Room.find_by(id: room.id)
      raise Errors::Unauthorized unless current&.direct_message? && current.accessible_to?(actor)
      current
    end

    def latest(room, user_id)
      AiDialoguePolicyRevision.where(room_id: room.id, user_id: user_id).order(revision: :desc).first
    end

    def latest_consent(record)
      record.ai_dialogue_consent_events.order(id: :desc).first
    end

    def exact_membership!(room, actor_id, peer_ids)
      rows = room.participants.pluck(:user_id, :id)
      unless peer_ids.size == 1 && rows.size == 2 &&
          rows.map(&:first).sort == [actor_id, peer_ids.first].sort
        raise Errors::Unauthorized
      end
      rows.to_h
    end

    def goal_current?(room, user_id, revision)
      AiConversationGoal.exists?(room: room, user_id: user_id, active: true, revision: revision)
    end

    def context_fingerprint(room)
      rows = AiRoomContextConsent.where(room_id: room.id).order(:user_id, :id)
        .pluck(:id, :user_id, :granted_at, :revoked_at, :updated_at)
      data = rows.map { |id, user, *times| [id, user, *times.map { |time| time&.utc&.iso8601(6) }] }
      Digest::SHA256.hexdigest(JSON.generate(data))
    end

    def current_dependencies?(record, actor, room)
      membership = exact_membership!(room, actor.id, [record.peer_id])
      return false unless membership.fetch(actor.id) == record.actor_membership_id &&
        membership.fetch(record.peer_id) == record.peer_membership_id
      PersonalEnablement.authorize!(actor: actor, expected_revision: record.personal_revision)
      RoomContextAccess.new.authorize!(room: room, actor: actor)
      if record.product_setup? && record.configuration.is_a?(Hash) &&
          record.configuration.key?("product_goal_source")
        config = record.snapshot.configuration
        return false unless config.product_goal_source == DialogueConfiguration::SHARED_GOAL &&
          config.instruction_revision == record.goal_revision
        goal = RoomInstructionGoal.load!(room: room, actor: actor, expected_revision: record.goal_revision)
        return false unless goal.sha256 == config.instruction_sha256
      else
        return false unless goal_current?(room, actor.id, record.goal_revision)
      end
      context_fingerprint(room) == record.context_fingerprint
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      false
    end

    def build_configuration!(room, actor, schedule:, channel:, instruction_revision:, knowledge_receipt:, script:,
        product_preset: nil, product_locale: nil, product_goal_source: nil, pilot_scope_fingerprint: nil)
      # Do not silently adopt a newer instruction or an unreviewed Knowledge
      # revision. Existing canonical validators enforce text and source ACL.
      instruction = nil
      unless instruction_revision.nil?
        raise Errors::InvalidSelection unless instruction_revision.instance_of?(Integer) && instruction_revision.positive?
        instruction = RoomInstructionGoal.load!(room: room, actor: actor, expected_revision: instruction_revision)
      end
      script = DialogueScript.new(script)
      configuration = DialogueConfiguration.new(schedule: schedule, channel: channel,
        instruction_revision: instruction_revision, instruction_sha256: instruction&.sha256,
        knowledge_receipt: knowledge_receipt, script: script,
        product_preset: product_preset, product_locale: product_locale, product_goal_source: product_goal_source,
        pilot_origin: (DialogueConfiguration::PILOT_ORIGIN if pilot_scope_fingerprint),
        pilot_scope_fingerprint: pilot_scope_fingerprint)
      raise Errors::InvalidSelection unless configuration_current?(configuration, actor, room)
      configuration
    end

    def configuration_current?(configuration, actor, room)
      if configuration.product_preset
        return false unless configuration.product_preset == PRODUCT_PRESET &&
          configuration.script&.sha256 == product_preset_script(configuration.product_locale).sha256
      end
      if configuration.instruction_revision
        instruction = RoomInstructionGoal.load!(room: room, actor: actor,
          expected_revision: configuration.instruction_revision)
        return false unless instruction.sha256 == configuration.instruction_sha256
      end
      if configuration.knowledge_receipt
        KnowledgeAssets.new.revalidate!(room: room, actor: actor, receipt: configuration.knowledge_receipt)
      end
      true
    rescue Errors::Unauthorized, Errors::ConsentRequired, Errors::InvalidSelection
      false
    end

    def blocked(reason, revision)
      DialogueEligibility::Decision.new(status: :blocked, reason: reason,
        policy_revision: revision).freeze
    end
  end
end
