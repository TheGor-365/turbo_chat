# frozen_string_literal: true

module AiWorkspace
  # DIA1a: immutable server-side configuration contract for an offline
  # dialogue eligibility check. This is NOT a durable policy or authorization
  # to read prompt text, enqueue, spend, generate or send.
  class DialoguePolicy
    MODES = %w[off suggest auto_limited autonomous].freeze
    attr_reader :actor_id, :room_id, :revision, :mode, :enabled_at,
      :allowed_peer_ids, :max_spend_ticks, :max_turns, :max_duration_seconds,
      :goal_revision, :configuration

    def initialize(actor_id:, room_id:, revision: 0, mode: "off", enabled_at: nil,
      allowed_peer_ids: [], max_spend_ticks: nil, max_turns: nil,
      max_duration_seconds: nil, goal_revision: nil, configuration: nil)
      unless positive_integer?(actor_id) && positive_integer?(room_id) &&
          revision.instance_of?(Integer) && revision >= 0 && MODES.include?(mode) &&
          allowed_peer_ids.is_a?(Array) &&
          allowed_peer_ids.all? { |id| positive_integer?(id) && id != actor_id } &&
          allowed_peer_ids.uniq == allowed_peer_ids &&
          (configuration.nil? || configuration.instance_of?(DialogueConfiguration))
        raise Errors::InvalidSelection, "Invalid dialogue policy."
      end
      if mode != "off" && (!positive_integer?(revision) || !enabled_at.is_a?(Time) ||
          allowed_peer_ids.empty? ||
          ![max_spend_ticks, max_turns, max_duration_seconds, goal_revision].all? { |n| positive_integer?(n) })
        raise Errors::InvalidSelection, "Incomplete dialogue policy."
      end

      @actor_id, @room_id, @revision = actor_id, room_id, revision
      @mode = mode.dup.freeze
      @enabled_at = enabled_at&.dup&.freeze
      @allowed_peer_ids = allowed_peer_ids.sort.freeze
      @max_spend_ticks, @max_turns = max_spend_ticks, max_turns
      @max_duration_seconds, @goal_revision = max_duration_seconds, goal_revision
      @configuration = configuration
      freeze
    end

    def off?
      mode == "off"
    end

    private

    def positive_integer?(value)
      value.instance_of?(Integer) && value.positive?
    end
  end
end
