require "test_helper"

class RevokedLoginSessionIntegrationTest < ActionDispatch::IntegrationTest
  test "a pre-logout cookie replay cannot authorize while an independent session remains valid" do
    jack = users(:one)
    room = rooms(:one)
    key = Rails.application.config.session_options.fetch(:key)
    first = open_session
    second = open_session

    [first, second].each do |browser|
      browser.post user_session_path, params: { user: { email: jack.email, password: "test-password-123" } }
      assert_equal 303, browser.response.status
      browser.get room_path(room)
      assert_equal 200, browser.response.status
    end

    old_cookie = first.cookies[key]
    assert old_cookie.present?
    assert_not_equal old_cookie, second.cookies[key]
    old_scope = first.request.session.fetch(ComposerDraftScope::SESSION_KEY).fetch("nonce")

    assert_difference "RevokedLoginSession.count", 1 do
      first.delete destroy_user_session_path
      assert_includes [302, 303], first.response.status
    end

    # Deterministic model of a late CookieStore response reinstalling the
    # authenticated cookie, without timing assumptions or driver resets.
    replay = open_session
    replay.cookies[key] = old_cookie
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      replay.get room_composer_draft_context_path(room)
      assert_equal 401, replay.response.status
      assert_nil replay.response.headers["Set-Cookie"]

      replay.get room_path(room)
      assert_includes [302, 303], replay.response.status
      assert_equal new_user_session_path, URI.parse(replay.response.location).path
      assert_nil replay.request.session[ComposerDraftScope::SESSION_KEY]
    end

    second.get room_path(room)
    assert_equal 200, second.response.status

    first.post user_session_path, params: { user: { email: jack.email, password: "test-password-123" } }
    assert_equal 303, first.response.status
    first.get room_path(room)
    assert_equal 200, first.response.status
    refute_equal old_scope, first.request.session.fetch(ComposerDraftScope::SESSION_KEY).fetch("nonce")
  end
end
