# frozen_string_literal: true

require "test_helper"
require "stringio"

class PilotCohortRoomBoundaryTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @owner, @customer = users(:one), users(:two)
    @outside = User.create!(email: "boundary-outside@example.test",
      password: "synthetic-password-123", display_name: "Boundary Outside")
    @other = User.create!(email: "boundary-other@example.test",
      password: "synthetic-password-123", display_name: "Boundary Other")
    @pilot = dm(@owner, @customer)
    @legacy = dm(@owner, @outside)
    @ordinary = dm(@outside, @other)
    @setting = "#{@pilot.id}:#{@owner.id}:#{@customer.id}"
  end

  test "legacy DM membership cannot expose room resources, lists or notification history in either direction" do
    legacy_message = @legacy.messages.create!(user: @owner, body: "Quarantine legacy confidential message")
    legacy_message.attachments.attach(io: StringIO.new("QUARANTINE LEGACY BYTES"),
      filename: "quarantine-legacy.txt", content_type: "text/plain")
    legacy_notification = Notification.record_message!(legacy_message, @outside)
    pilot_message = @pilot.messages.create!(user: @customer, body: "Pilot permitted history")
    pilot_notification = Notification.record_message!(pilot_message, @owner)
    ordinary_message = @ordinary.messages.create!(user: @other, body: "Ordinary permitted history")
    ordinary_notification = Notification.record_message!(ordinary_message, @outside)

    with_cohort(@setting) do
      [@owner, @outside].each do |actor|
        sign_in actor
        assert_not @legacy.accessible_to?(actor)
        get room_path(@legacy)
        assert_response :forbidden
        get sync_room_messages_path(@legacy), params: {after_id: 0}, as: :turbo_stream
        assert_response :forbidden
        get search_room_messages_path(@legacy), params: {q: "Quarantine"}, as: :turbo_stream
        assert_response :forbidden
        get presence_room_path(@legacy), as: :json
        assert_response :forbidden
        get room_composer_draft_context_path(@legacy)
        assert_response :forbidden
        get room_ai_workspace_path(@legacy)
        assert_response :forbidden
        get room_ai_knowledge_assets_path(@legacy), as: :json
        assert_response :forbidden
        get room_ai_deliverables_path(@legacy)
        assert_response :forbidden
        get chat_attachment_path(legacy_message.attachments.first)
        assert_response :not_found
        assert_no_difference ["Message.count", "ConversationReadState.count"] do
          post room_messages_path(@legacy), params: {message: {body: "Forbidden write"}}, as: :turbo_stream
          assert_response :forbidden
          post read_room_path(@legacy), params: {last_read_message_id: legacy_message.id}
          assert_response :forbidden
        end

        get rooms_path
        assert_response :success
        assert_select "#direct-rooms a[href=?]", room_path(@legacy), count: 0
        get inbox_rooms_path, as: :json
        assert_not_includes JSON.parse(response.body).fetch("direct"), room_path(@legacy)
        get switcher_rooms_path, params: {visibility: "private", current_id: @legacy.id}
        assert_response :success
        result = JSON.parse(response.body)
        assert_nil result.fetch("current")
        assert_not_includes result.fetch("rooms").pluck("id"), @legacy.id

        get notifications_path, params: {q: "Quarantine", room_id: @legacy.id}
        assert_response :success
        assert_not_includes response.body, legacy_message.body
        assert_not_includes response.body, "quarantine-legacy.txt"
        assert_not Notification.visible_to(actor).where(room_id: @legacy.id).exists?
        assert @legacy.participants.exists?(user_id: actor.id), "quarantine must preserve stored membership"
        sign_out actor
      end

      sign_in @owner
      assert @pilot.accessible_to?(@owner)
      get room_path(@pilot)
      assert_response :success
      assert_includes response.body, pilot_message.body
      assert Notification.visible_to(@owner).exists?(pilot_notification.id)
      sign_out @owner

      sign_in @outside
      assert @ordinary.accessible_to?(@outside)
      get room_path(@ordinary)
      assert_response :success
      assert_includes response.body, ordinary_message.body
      assert Notification.visible_to(@outside).exists?(ordinary_notification.id)
      post read_notification_path(legacy_notification)
      assert_response :not_found
      post read_all_notifications_path
      assert_response :see_other
      assert_nil legacy_notification.reload.read_at
      assert ordinary_notification.reload.read_at.present?
    end
    assert Message.exists?(legacy_message.id)
    assert legacy_message.attachments.attached?
    assert Notification.exists?(legacy_notification.id)
  end

  test "former pilot authors leave rooms quarantined even after their membership disappears" do
    public_room = Room.create!(name: "Former mixed public", kind: "public_room",
      is_private: false, owner: @outside)
    public_room.joinables.create!(user: @owner)
    public_room.joinables.create!(user: @outside)
    stale_message = public_room.messages.create!(user: @owner, body: "Former pilot public evidence")
    public_room.joinables.where(user: @owner).destroy_all

    group = Room.create!(name: "Former mixed private group", kind: "private_group",
      is_private: true, owner: @outside)
    group.participants.create!(user: @outside, group_role: "owner")
    group.participants.create!(user: @owner, group_role: "member")
    asset = AiKnowledgeAsset.create!(room: group, owner: @owner, body: "Former pilot knowledge evidence")
    group.participants.where(user: @owner).destroy_all

    with_cohort(@setting) do
      sign_in @outside
      [public_room, group].each do |room|
        assert_not room.accessible_to?(@outside)
        get room_path(room)
        assert_response :forbidden
      end
      get rooms_path
      assert_response :success
      assert_select "#public-room-directory", text: /Former mixed public/, count: 0
      assert_select "#private-group-rooms", text: /Former mixed private group/, count: 0
      get switcher_rooms_path, params: {visibility: "public", current_id: public_room.id}
      assert_nil JSON.parse(response.body).fetch("current")
      get notifications_path, params: {q: "Former pilot"}
      assert_not_includes response.body, stale_message.body
      get room_ai_knowledge_assets_path(group), as: :json
      assert_response :forbidden
    end

    # The independent setting is NOT a destructive migration.
    assert Message.exists?(stale_message.id)
    assert AiKnowledgeAsset.exists?(asset.id)
    assert public_room.joinables.exists?(user: @outside)
    assert group.participants.exists?(user: @outside)
    with_cohort(nil) do
      assert public_room.accessible_to?(@outside)
      assert group.accessible_to?(@outside)
    end
  end

  test "historical outsider content in the exact pilot DM invalidates the configured boundary" do
    membership = @pilot.participants.create!(user: @outside)
    contamination = @pilot.messages.create!(user: @outside, body: "Foreign historical content")
    membership.destroy!
    assert_equal [@owner.id, @customer.id].sort, @pilot.participants.order(:user_id).pluck(:user_id)

    with_cohort(@setting) do
      assert_not PilotCohortAccess.new.valid?
      sign_in @owner
      get room_path(@pilot)
      assert_response :forbidden
      get rooms_path
      assert_response :success
      assert_select "#direct-rooms a[href=?]", room_path(@pilot), count: 0
      assert_not Notification.visible_to(@owner).where(room_id: @pilot.id).exists?
      assert_no_difference "Message.count" do
        post room_messages_path(@pilot), params: {message: {body: "Do not admit"}}, as: :turbo_stream
        assert_response :forbidden
      end
    end
    assert Message.exists?(contamination.id)
  end

  private

  def dm(first, second)
    Room.create_private_room([first, second], "private_#{[first.id, second.id].sort.join('_')}")
  end

  def with_cohort(value)
    previous = ENV[PilotCohortAccess::ENV_KEY]
    ENV[PilotCohortAccess::ENV_KEY] = value
    yield
  ensure
    ENV[PilotCohortAccess::ENV_KEY] = previous
  end
end
