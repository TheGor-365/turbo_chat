# frozen_string_literal: true

require "test_helper"
require "stringio"

class PilotCohortAccessTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @owner, @customer = users(:one), users(:two)
    @owner.update!(display_name: "Pilot Owner")
    @customer.update!(display_name: "Pilot Customer")
    @outsider = User.create!(email: "cohort-outside@example.test",
      password: "synthetic-password-123", display_name: "Outside Member")
    @other = User.create!(email: "cohort-other@example.test",
      password: "synthetic-password-123", display_name: "Outside Colleague")
    @dm = Room.create_private_room([@owner, @customer],
      "private_#{[@owner.id, @customer.id].sort.join('_')}")
    @setting = "#{@dm.id}:#{@owner.id}:#{@customer.id}"
  end

  test "exact cohort uses existing DM and hides users and avatars in both directions independently of AI" do
    [@customer, @outsider].each do |actor|
      actor.avatar.attach(io: StringIO.new("synthetic-avatar"), filename: "avatar.jpg", content_type: "image/jpeg")
    end

    with_cohort(@setting) do
      with_setting(AiWorkspace::DialoguePilotScope::ENV_KEY, nil) do
        sign_in @owner
        get rooms_path, params: {people: @customer.chat_label}
        assert_response :success
        assert_select "#users [data-profile-label-user-id=?]", @customer.id.to_s, count: 1
        get rooms_path, params: {people: @outsider.chat_label}
        assert_select "#users .sd-user-item", count: 0

        assert_no_difference ["Room.count", "Participant.count"] do
          post start_user_conversation_path(@customer)
          assert_redirected_to room_path(@dm)
          post start_user_conversation_path(@outsider)
          assert_response :not_found
        end
        get user_avatar_path(@customer)
        assert_response :success
        get user_avatar_path(@outsider)
        assert_response :not_found

        sign_out @owner
        sign_in @outsider
        get rooms_path, params: {people: "Pilot"}
        assert_select "#users .sd-user-item", count: 0
        get rooms_path, params: {people: @other.chat_label}
        assert_select "#users [data-profile-label-user-id=?]", @other.id.to_s, count: 1
        assert_no_difference ["Room.count", "Participant.count"] do
          post start_user_conversation_path(@customer)
          assert_response :not_found
        end
        get user_avatar_path(@customer)
        assert_response :not_found

        assert_difference "Room.count", 1 do
          post start_user_conversation_path(@other)
        end
        assert_response :see_other
      end
    end
  end

  test "public discovery and membership ingress exclude pilot users and legacy mixed rooms" do
    outside_room = Room.create!(name: "Outside public room", kind: "public_room",
      is_private: false, owner: @other)
    mixed_room = Room.create!(name: "Legacy mixed public", kind: "public_room",
      is_private: false, owner: @other)
    mixed_room.joinables.create!(user: @customer)
    with_cohort(@setting) do
      sign_in @customer
      get rooms_path
      assert_select "#public-room-directory form[action=?]", join_room_path(outside_room), count: 0
      post search_rooms_path, params: {name_search: outside_room.name}, as: :turbo_stream
      assert_response :success
      assert_not_includes response.body, outside_room.name
      assert_no_difference ["Room.count", "Joinable.count"] do
        post rooms_path, params: {room: {name: "Forbidden public create"}}
        assert_response :forbidden
        post join_room_path(outside_room)
        assert_response :not_found
      end

      sign_out @customer
      sign_in @outsider
      get rooms_path
      assert_select "#public-room-directory form[action=?]", join_room_path(outside_room), count: 1
      assert_select "#public-room-directory form[action=?]", join_room_path(mixed_room), count: 0
      post search_rooms_path, params: {name_search: mixed_room.name}, as: :turbo_stream
      assert_not_includes response.body, mixed_room.name
      assert_no_difference "Joinable.count" do
        post join_room_path(mixed_room)
        assert_response :not_found
      end
      assert_difference "Joinable.count", 1 do
        post join_room_path(outside_room)
      end
      assert_redirected_to room_path(outside_room)
    end
  end

  test "private group invitation issuance and old acceptance are blocked in both directions" do
    outside_group = create_group(@outsider, "Outside private group")
    pilot_group = create_group(@owner, "Legacy pilot group")
    old_to_pilot = outside_group.private_group_invitations.create!(user: @customer,
      invited_by: @outsider, status: "pending")
    old_from_pilot = pilot_group.private_group_invitations.create!(user: @other,
      invited_by: @owner, status: "pending")

    with_cohort(@setting) do
      sign_in @outsider
      assert_no_difference "PrivateGroupInvitation.count" do
        post invite_private_group_path(outside_group), params: {user_id: @owner.id}
        assert_response :not_found
      end
      assert_difference "PrivateGroupInvitation.count", 1 do
        post invite_private_group_path(outside_group), params: {user_id: @other.id}
      end
      assert_response :see_other
      ordinary_invite = outside_group.private_group_invitations.find_by!(user: @other)
      sign_out @outsider

      sign_in @owner
      assert_no_difference ["Room.count", "PrivateGroupInvitation.count"] do
        post private_groups_path, params: {private_group: {name: "Forbidden group"}}
        assert_response :forbidden
        post invite_private_group_path(pilot_group), params: {user_id: @outsider.id}
        assert_response :not_found
      end
      sign_out @owner

      sign_in @customer
      get rooms_path
      assert_select "[data-group-invitation-id=?]", old_to_pilot.id.to_s, count: 0
      assert_no_difference "Participant.count" do
        post accept_private_group_invitation_path(old_to_pilot)
        assert_response :not_found
      end
      assert_equal "pending", old_to_pilot.reload.status
      sign_out @customer

      sign_in @other
      get rooms_path
      assert_select "[data-group-invitation-id=?]", old_from_pilot.id.to_s, count: 0
      assert_no_difference "Participant.count" do
        post accept_private_group_invitation_path(old_from_pilot)
        assert_response :not_found
      end
      assert_equal "pending", old_from_pilot.reload.status
      assert_difference "Participant.count", 1 do
        post accept_private_group_invitation_path(ordinary_invite)
      end
      assert_redirected_to room_path(outside_group)
      assert_equal "accepted", ordinary_invite.reload.status
    end
  end

  test "explicit invalid settings fail closed while absent setting preserves ordinary discovery" do
    sign_in @owner
    ["", "invalid", "#{@dm.id}:#{@owner.id}:#{@outsider.id}"].each do |raw|
      with_cohort(raw) do
        get rooms_path, params: {people: @customer.chat_label}
        assert_response :success
        assert_select "#users .sd-user-item", count: 0
        assert_no_difference "Room.count" do
          post start_user_conversation_path(@customer)
          assert_response :not_found
        end
      end
    end

    with_cohort(nil) do
      get rooms_path, params: {people: @outsider.chat_label}
      assert_response :success
      assert_select "#users [data-profile-label-user-id=?]", @outsider.id.to_s, count: 1
      assert_difference "Room.count", 1 do
        post start_user_conversation_path(@outsider)
      end
      assert_response :see_other
    end
  end

  private

  def with_cohort(value, &block)
    with_setting(PilotCohortAccess::ENV_KEY, value, &block)
  end

  def with_setting(key, value)
    previous = ENV[key]
    ENV[key] = value
    yield
  ensure
    ENV[key] = previous
  end

  def create_group(owner, name)
    room = Room.create!(name: name, kind: "private_group", is_private: true, owner: owner)
    room.participants.create!(user: owner, group_role: "owner")
    room
  end
end
