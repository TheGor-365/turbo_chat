# frozen_string_literal: true

# Explicit service-test preparation. Use the production preflight and signer,
# not a stub of authorization. Negative cases can call the service directly
# or reuse a previously signed envelope to exercise stale-review behavior.
module PreparedDraftReviewFixture
  def signed_draft_args(args)
    actor, room, request_id = args.values_at(:actor, :room, :request_id)
    prepared = AiWorkspace::OwnDraftPreflight.new.prepare(
      **args.slice(:actor, :room, :draft_text, :preset_id, :target_locale,
        :writing_language, :writing_tone), approved_preview: true)
    revision = AiWorkspace::PersonalEnablement.authorize!(actor: actor).revision
    base = {actor: actor, room: room, prepared: prepared,
      request_id: request_id, personal_revision: revision}
    token = if args[:context_snapshot]
      AiWorkspace::PreparedSpendReview.issue_contextual_draft!(**base,
        snapshot: args[:context_snapshot])
    else
      AiWorkspace::PreparedSpendReview.issue_own_draft!(**base)
    end
    args.merge(prepared_review_token: token)
  end
end
