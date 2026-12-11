require "test_helper"

class ComposerDraftScopeIntegrationTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "authorized room scope survives reload but rotates on logout and authentication" do
    jack = users(:one)
    room = rooms(:one)
    sign_in jack
    get room_path(room)
    assert_response :success
    assert_match(/private/, response.headers.fetch("Cache-Control"))
    assert_match(/no-store/, response.headers.fetch("Cache-Control"))
    first = request.session.fetch(ComposerDraftScope::SESSION_KEY)
    assert_equal jack.id.to_s, first.fetch("actor_id")
    get room_path(room)
    assert_response :success
    assert_equal first, request.session.fetch(ComposerDraftScope::SESSION_KEY)

    delete destroy_user_session_path
    assert_response :redirect
    assert_nil request.session[ComposerDraftScope::SESSION_KEY]
    get room_path(room)
    assert_redirected_to new_user_session_path
    assert_nil request.session[ComposerDraftScope::SESSION_KEY]

    sign_in jack
    get room_path(room)
    assert_response :success
    refute_equal first.fetch("nonce"), request.session.fetch(ComposerDraftScope::SESSION_KEY).fetch("nonce")
  end

  test "read-only composer revalidation returns current membership binding without allocating or revealing text" do
    jack = users(:one)
    room = Room.create!(name: "Staging validation scope")
    membership = room.joinables.create!(user: jack)
    sign_in jack
    # Persist the actual authenticated session before testing a probe that
    # intentionally never commits CookieStore, even when it returns 409.
    get root_path
    assert_response :success
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      get room_composer_draft_context_path(room)
      assert_response :conflict
      assert_nil response.headers["Set-Cookie"]
      assert_nil request.session[ComposerDraftScope::SESSION_KEY]
      get room_path(room)
      assert_response :success
      first = controller.view_assigns.fetch("composer_draft_context").stringify_keys
      get room_composer_draft_context_path(room)
      assert_response :success
      assert_equal first, response.parsed_body
      assert_nil response.headers["Set-Cookie"]
      assert_equal "private, no-store", response.headers["Cache-Control"]
      assert_equal %w[actor_id room_binding room_id scope], response.parsed_body.keys.sort
      membership.destroy!
      get room_composer_draft_context_path(room)
      assert_response :forbidden
      assert_nil response.headers["Set-Cookie"]
      assert_empty response.body
      room.joinables.create!(user: jack)
      get room_composer_draft_context_path(room)
      assert_response :success
      assert_equal first.fetch("scope"), response.parsed_body.fetch("scope")
      refute_equal first.fetch("room_binding"), response.parsed_body.fetch("room_binding")
      delete destroy_user_session_path
      get room_composer_draft_context_path(room)
      assert_response :unauthorized
      assert_nil response.headers["Set-Cookie"]
    end
  end

  test "unauthorized room does not allocate a draft namespace" do
    jack = users(:one)
    room = Room.create!(name: "Draft scope inaccessible staging")
    sign_in jack
    get room_path(room)
    assert_response :forbidden
    assert_nil request.session[ComposerDraftScope::SESSION_KEY]
    assert_nil controller.view_assigns["composer_draft_context"]
  end
end
