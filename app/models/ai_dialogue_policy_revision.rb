# frozen_string_literal: true

# Append-only configuration/audit. Historical membership IDs intentionally
# have no FK; deleting/recreating a membership must invalidate the revision.
class AiDialoguePolicyRevision < ApplicationRecord
  belongs_to :room
  belongs_to :user
  has_many :ai_dialogue_consent_events

  validates :revision, numericality: { only_integer: true, greater_than: 0 },
    uniqueness: { scope: [:room_id, :user_id] }
  validates :mode, inclusion: { in: AiWorkspace::DialoguePolicy::MODES }
  validates :publication_origin, inclusion: { in: %w[unclassified offline product_setup] }

  def product_setup?
    publication_origin == "product_setup"
  end

  # Product provenance is retained; live origin is explicit, immutable and
  # distinct from all preview/rehearsal configurations. Never infer it from mode.
  def pilot_live?
    product_setup? && configuration.is_a?(Hash) &&
      configuration["pilot_origin"] == AiWorkspace::DialogueConfiguration::PILOT_ORIGIN
  end

  def readonly?
    persisted? || super
  end

  def snapshot
    AiWorkspace::DialoguePolicy.new(actor_id: user_id, room_id: room_id,
      revision: revision, mode: mode, enabled_at: enabled_at&.to_time,
      allowed_peer_ids: peer_id ? [peer_id] : [], max_spend_ticks: max_spend_ticks,
      max_turns: max_turns, max_duration_seconds: max_duration_seconds,
      goal_revision: goal_revision,
      configuration: configuration && AiWorkspace::DialogueConfiguration.from_storage(configuration))
  end
end
