require "test_helper"

class RoomAiContextTasksControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @room.messages.create!(user: @bob, body: "Please propose the next steps.")
  end

  def signed_params
    request_id = SecureRandom.uuid
    review = AiWorkspace::PreparedSpendReview.issue_legacy_context!(
      actor: @alice, room: @room, kind: "client_brief", request_id: request_id,
      personal_revision: AiWorkspace::PersonalEnablement.read(actor: @alice).revision,
      access: AiWorkspace::RoomContextAccess::Independent.new)
    { task: { kind: "client_brief", request_id: request_id, consent: "1",
      prepared_review_token: review.token } }
  end

  test "context tasks are disabled independently in test and cannot publish" do
    sign_in @alice
    count = Message.count
    post generate_room_ai_context_task_path(@room), params: {
      task: { kind: "client_brief", request_id: SecureRandom.uuid, consent: "1" }
    }
    assert_response :service_unavailable
    assert_equal count, Message.count
    assert_equal "no-store", response.headers["Cache-Control"].split(", ").last
  end

  test "unapproved participant history and forged tasks are denied" do
    AiRoomContextConsent.find_or_initialize_by(room: @room, user: @alice).grant!
    sign_in @alice
    AiWorkspace::ContextTaskGeneration.stub(:enabled?, true) do
      post generate_room_ai_context_task_path(@room), params: {
        task: { kind: "client_proposal", request_id: SecureRandom.uuid, consent: "1" }
      }
      assert_response :unprocessable_entity
      assert_not_includes response.body, "Please propose"

      post generate_room_ai_context_task_path(@room), params: {
        task: { kind: "arbitrary_prompt", request_id: SecureRandom.uuid, consent: "1" }
      }
      assert_response :unprocessable_entity
    end
  end
  test "returns only room-owned source links and never creates a message" do
    [@alice, @bob].each do |member|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: member).grant!
    end
    incoming = @room.messages.first
    output = AiWorkspace::ContextTaskGeneration::Result.new(
      text: "Review [M#{incoming.id}]", kind: "client_brief", model: "fake",
      source_ids: [incoming.id], omitted: 0, cost_ticks: 0
    )
    fake = Object.new
    fake.define_singleton_method(:call) { |**_| output }
    sign_in @alice
    before = Message.count
    assert_equal({ incoming.id => room_path(@room, focus: incoming.id) },
      AiWorkspace::SourceLinks.for_room!(room: @room, ids: [incoming.id]))
    assert AiWorkspace::RoomContextAccess.new.authorize!(room: @room, actor: @alice).ready
    AiWorkspace::ContextTaskGeneration.stub(:enabled?, true) do
      AiWorkspace::ContextTaskGeneration.stub(:new, ->(**_opts) { fake }) do
        post generate_room_ai_context_task_path(@room), params: signed_params
      end
    end
    assert_response :success
    body = JSON.parse(response.body)
    assert_equal({ incoming.id.to_s => room_path(@room, focus: incoming.id) }, body.fetch("source_links"))
    assert_equal [incoming.id], body.fetch("source_message_ids")
    assert body.key?("structured_review")
    assert_nil body.fetch("structured_review")
    assert_equal before, Message.count
  end

  test "mock model structured brief reaches H4 review with source checks and zero chat writes" do
    [@alice, @bob].each do |member|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: member).grant!
    end
    source = @room.messages.first
    brief = [
      "## Objective", "- Diagnose checkout HTTP 422 [M#{source.id}]",
      "## Requirements", "- Inspect permitted parameters [M#{source.id}]",
      "## Constraints", "- Client constraints: To confirm",
      "## Deliverables", "- Exact deliverables: To confirm",
      "## Acceptance Criteria", "- Acceptance tests: To confirm",
      "## Open Questions", "- Price and deadline: To confirm"
    ].join("\n")
    fake_output = AiWorkspace::ContextTaskGeneration::Result.new(
      text: brief, kind: "client_brief", model: "test-double",
      source_ids: [source.id], omitted: 0, cost_ticks: 0,
      structured_review: { version: 1, complete: true,
        warnings: [], review_state: "pending_manual_review" }
    )
    fake = Object.new
    fake.define_singleton_method(:call) { |**_| fake_output }
    sign_in @alice
    before = Message.count
    AiWorkspace::ContextTaskGeneration.stub(:enabled?, true) do
      AiWorkspace::ContextTaskGeneration.stub(:new, ->(**_opts) { fake }) do
        post generate_room_ai_context_task_path(@room), params: signed_params
      end
    end
    assert_response :success
    payload = JSON.parse(response.body)
    assert_equal true, payload.dig("structured_review", "complete")
    assert_equal "pending_manual_review", payload.dig("structured_review", "review_state")
    assert_equal "0.000000", payload.fetch("cost_usd")
    assert_equal [source.id], payload.fetch("source_message_ids")
    assert_equal({ source.id.to_s => room_path(@room, focus: source.id) },
      payload.fetch("source_links"))

    post room_ai_deliverable_review_path(@room), params: {
      deliverable: { kind: payload.fetch("kind"), text: payload.fetch("text") }
    }
    assert_response :success
    assert_select "#h4-typed-results .sd-h4-entry", count: 6
    assert_select "#h4-typed-results .sd-h4-status[data-status=inferred]", count: 2
    assert_select "#h4-typed-results .sd-h4-status[data-status=needs_confirmation]", count: 4
    assert_select "#h4-typed-results a[href=?]",
      room_path(@room, focus: source.id), count: 2
    assert_equal before, Message.count
    assert_equal "private, no-store", response.headers["Cache-Control"]

    AiRoomContextConsent.find_by!(room: @room, user: @bob).revoke!
    post room_ai_deliverable_review_path(@room), params: {
      deliverable: { kind: "client_brief", text: brief }
    }
    assert_response :forbidden
    assert_not_includes response.body, "Diagnose checkout"
    assert_equal before, Message.count
  end

  test "foreign or deleted citation IDs fail closed even if a generator returns them" do
    [@alice, @bob].each do |member|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: member).grant!
    end
    outsider_room = Room.create!(name: "Outside", kind: "private_group", is_private: true, owner: @bob)
    outsider_room.participants.create!(user: @bob, group_role: "owner")
    foreign = outsider_room.messages.create!(user: @bob, body: "Do not expose this source")
    result = AiWorkspace::ContextTaskGeneration::Result.new(
      text: "False citation", kind: "client_brief", model: "fake",
      source_ids: [foreign.id], omitted: 0, cost_ticks: 0
    )
    fake = Object.new
    fake.define_singleton_method(:call) { |**_| result }
    sign_in @alice
    AiWorkspace::ContextTaskGeneration.stub(:enabled?, true) do
      AiWorkspace::ContextTaskGeneration.stub(:new, ->(**_opts) { fake }) do
        post generate_room_ai_context_task_path(@room), params: signed_params
      end
    end
    assert_response :unprocessable_entity
    assert_not_includes response.body, "Do not expose this source"
  end

  test "source deep links enforce same-room focus and revocation on each GET" do
    original = @room.messages.first
    another = Room.create!(name: "Private source scope", kind: "private_group",
      is_private: true, owner: @bob)
    another.participants.create!(user: @bob, group_role: "owner")
    foreign = another.messages.create!(user: @bob, body: "Cross-room source is private")

    sign_in @alice
    get room_path(@room, focus: original.id)
    assert_response :success
    assert_select "#message_#{original.id}", count: 1
    assert_select ".message-focus-return[href=?]", room_path(@room), count: 1

    get room_path(@room, focus: foreign.id)
    assert_response :not_found
    assert_not_includes response.body, "Cross-room source is private"
    get room_path(@room, focus: "invalid")
    assert_response :bad_request

    @room.participants.where(user: @alice).delete_all
    get room_path(@room, focus: original.id)
    assert_response :forbidden
    get room_path(another, focus: foreign.id)
    assert_response :forbidden
  end


  test "peer-only grant permits response but revoked source suppresses returned candidate" do
    incoming = @room.messages.first
    grant = AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob)
    grant.grant!
    output = AiWorkspace::ContextTaskGeneration::Result.new(
      text: "Candidate requiring review", model: "fake", kind: "client_brief", 
      source_ids: [incoming.id], omitted: 0, cost_ticks: 0)
    fake = Object.new
    fake.define_singleton_method(:call) { |**_opts| output }
    sign_in @alice
    before = Message.count
    AiWorkspace::ContextTaskGeneration.stub(:enabled?, true) do
      AiWorkspace::ContextTaskGeneration.stub(:new, ->(**_opts) { fake }) do
        signed = signed_params
        post generate_room_ai_context_task_path(@room), params: signed
        assert_response :success
        assert_equal [incoming.id], JSON.parse(response.body).fetch("source_message_ids")
        grant.revoke!
        post generate_room_ai_context_task_path(@room), params: signed
        assert_response :unprocessable_entity
        assert_not_includes response.body, output.text
      end
    end
    assert_equal before, Message.count
  end

  test "missing or malformed signed review is rejected before service creation" do
    AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob).grant!
    sign_in @alice
    AiWorkspace::ContextTaskGeneration.stub(:enabled?, true) do
      AiWorkspace::ContextTaskGeneration.stub(:new, ->(**_opts) { flunk "Service must not be constructed" }) do
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          [nil, "x" * 4097].each do |token|
            post generate_room_ai_context_task_path(@room), params: {
              task: { consent: "1", request_id: SecureRandom.uuid, prepared_review_token: token, kind: "client_brief" }
            }, as: :json
            assert_response :unprocessable_entity
          end
        end
      end
    end
  end
end
