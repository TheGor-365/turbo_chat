# frozen_string_literal: true

module AiWorkspace
  # Deployment-side opt-in for synthetic non-production tests only.
  # A scope never authorizes spend, provider calls or Send.
  class DialogueOfflineScope
    ENV_KEY = "TURBO_CHAT_OFFLINE_DIALOGUE_SCOPE"
    FORMAT = /\A([1-9][0-9]{0,17}):([1-9][0-9]{0,17}):([1-9][0-9]{0,8}):([1-9][0-9]{0,17})\z/
    Scope = Struct.new(:actor_id, :room_id, :revision, :consent_event_id, keyword_init: true)

    def self.current
      return unless Rails.env.test? || Rails.env.development?
      value = ENV[ENV_KEY]
      match = FORMAT.match(value) if value && value.bytesize <= 66 && value.valid_encoding?
      return unless match
      actor, room, revision, consent = match.captures.map(&:to_i)
      Scope.new(actor_id: actor, room_id: room, revision: revision, consent_event_id: consent).freeze
    end

    def self.current_policy(scope, actor, room)
      return unless scope == current && scope.actor_id == actor.id && scope.room_id == room.id
      policy = AiDialoguePolicyRevision.where(room: room, user: actor).order(revision: :desc).first
      return unless policy && !policy.product_setup? && policy.revision == scope.revision && policy.mode != "off"
      consent = policy.ai_dialogue_consent_events.order(id: :desc).first
      policy if consent&.granted? && consent.id == scope.consent_event_id
    end
  end
end
