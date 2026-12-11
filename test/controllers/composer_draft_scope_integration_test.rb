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
