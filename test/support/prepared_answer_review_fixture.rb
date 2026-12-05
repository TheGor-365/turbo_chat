# frozen_string_literal: true

# Test-only explicit preparation through the same compiler and signer as the
# free Preview endpoint. Do not stub verification or implicitly sign failures.
module PreparedAnswerReviewFixture
  def signed_answer_args(args)
    request = AiWorkspace::GenerationOrchestrator::Request.new(
      **args.slice(:actor, :room, :request_id, :expected_goal_revision,
        :confirmed, :draft_text, :source_token, :selected_ids, :reply_target_id,
        :writing_overrides, :knowledge_ids), mode: "answer", goal_source: "room_instructions")
    planner = AiWorkspace::GenerationOrchestrator.new(access: AiWorkspace::RoomContextAccess::Independent.new)
    plan = planner.prepare(request: request)
    compiled = AiWorkspace::GenerationInputContract.build!(plan: plan, request: request)
    args.merge(prepared_review_token: answer_review_token(request, compiled))
  end

  def answer_review_token(request, compiled)
    AiWorkspace::PreparedSpendReview.issue_answer!(
      actor: request.actor, room: request.room, compiled: compiled,
      request_id: request.request_id,
      personal_revision: AiWorkspace::PersonalEnablement.authorize!(actor: request.actor).revision)
  end
end
