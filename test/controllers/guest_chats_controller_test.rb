require "test_helper"
require "minitest/mock"

class GuestChatsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "only the operator can end guest access and stale tabs cannot write" do
    owner, other = users(:one), users(:two)
    path = address(owner)
    browser = open_session
    key = enter(browser, path)
    browser.post path, params: {visit_key: key, body: "Is pickup available?"}
    visit = GuestVisit.find_by!(key_digest: key)
    url = room_guest_access_path(visit.room)
    sign_in other
    # The background status read skips session commits. Establish a browser session first.
    get rooms_path
    assert_response :success
    get url
    assert_response :not_found
    delete url
    assert_response :not_found
    assert_nil visit.reload.revoked_at
    sign_out other
    sign_in owner
    # The background status read skips session commits. Establish a browser session first.
    get rooms_path
    assert_response :success
    get url
    assert_equal({"active" => true}, response.parsed_body)
    delete url
    assert_equal({"active" => false}, response.parsed_body)
    ended = visit.reload.revoked_at
    assert ended
    delete url
    assert_response :not_found
    assert_equal ended, visit.reload.revoked_at
    assert_no_difference "Message.count" do
      browser.post path, params: {visit_key: key, body: "Late question"}
      assert_equal 404, browser.response.status
      post room_messages_path(visit.room), params: {message: {body: "Late answer"}}
      assert_response :forbidden
    end
  end

  test "the human shortcut is a single manual opener without AI permissions or charges" do
    owner = users(:one)
    browser = open_session
    path = address(owner)
    key = enter(browser, path)
    assert_no_difference ["AiDialogueConsentEvent.count", "AiUsageReservation.count",
      "AiRoomContextConsent.count"] do
      assert_difference ["GuestVisit.count", "Message.count"], 1 do
        2.times do
          browser.post path, params: {contact: "person", visit_key: key, body: "Ignored",
            ai_assisted: true, send_variant: "ai"}
          assert_equal 303, browser.response.status
        end
      end
      visit = GuestVisit.find_by!(key_digest: key)
      assert_equal [[visit.visitor_id, I18n.t("guest.request_text"), false, "manual"]],
        visit.room.messages.pluck(:user_id, :body, :ai_assisted, :origin)
      sign_in owner
      assert_no_difference "Message.count" do
        post room_messages_path(visit.room), params: {message: {send_variant: "ai", body: "Answer"}}
        assert_response :forbidden
      end
    end
  end

  test "guest approval binds to the published setup and withdrawal closes both grants" do
    owner = users(:one)
    path = address(owner)
    browser = open_session
    key = enter(browser, path)
    browser.post path, params: {visit_key: key, body: "When do you open?"}
    visit = GuestVisit.find_by!(key_digest: key)
    room = visit.room
    read = lambda do
      browser.get path + ".json", headers: {"X-Visit-Key" => key}
      browser.response.parsed_body.fetch("choice")
    end
    change = lambda do |action, state, expected = 200|
      browser.post path, params: {visit_key: key, assistant: action, confirmed: "1",
        version: state.fetch("version"), user_id: owner.id, granted: true}
      assert_equal expected, browser.response.status
    end
    assert_no_difference ["AiUsageReservation.count", "Message.count"] do
      initial = read.call
      assert_equal "off", initial["state"]
      change.call("approve", initial, 409)
      change.call("context", initial)
      assert_equal "waiting", read.call["state"]
      assert_not AiRoomContextConsent.enabled_for?(room: room, user: owner)
      assert AiRoomContextConsent.enabled_for?(room: room, user: visit.visitor)
      AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
        assert_raises(AiWorkspace::Errors::Unauthorized) do
          AiWorkspace::AnswerGeneration.new.call(actor: owner, room: room, request_id: SecureRandom.uuid,
            expected_goal_revision: 1, confirmed: true)
        end
      end
      AiRoomContextConsent.create!(room: room, user: owner).grant!
      RoomAiInstructionRevision.create!(room: room, editor: owner, revision_number: 1,
        content: "Private owner instructions. Answer only opening hours and hand off pricing.")
      store = AiWorkspace::DialoguePolicyStore.new
      args = {actor: owner, room: room, expected_revision: 0, preset: "clarify_and_handoff_v1",
        locale: "en", goal_source: "room_instructions", use_instruction: true,
        max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
        schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC",
          windows: (1..7).map { |day| [day, 0, 1440] })}
      review = store.review_product_preset!(**args)
      store.apply_product_preset!(**args, review_token: review.fetch(:review_token), confirmed: true)
      terms = read.call
      assert_equal "review", terms["state"]
      assert_not_includes terms.to_json, "Private owner"
      change.call("approve", terms)
      approved = read.call
      assert_equal "approved", approved["state"]
      change.call("approve", terms, 409)
      change.call("withdraw", approved)
      assert_equal "off", read.call["state"]
      change.call("context", initial, 409)
      assert_equal [true, false], AiDialogueConsentEvent.where(user: visit.visitor).order(:id).pluck(:granted)
      assert_not AiRoomContextConsent.enabled_for?(room: room, user: visit.visitor)
      assert AiRoomContextConsent.enabled_for?(room: room, user: owner)
      change.call("context", read.call)
      travel 3.hours do
        assert_not AiRoomContextConsent.enabled_for?(room: room, user: visit.visitor)
      end
      visit.revoke!
      assert AiRoomContextConsent.find_by!(room: room, user: visit.visitor).revoked_at
    end
  end

  def address(operator)
    guest_chat_path(link: operator.signed_id(purpose: :guest_chat, expires_in: 7.days))
  end

  def enter(browser, path)
    browser.get path
    assert_equal 200, browser.response.status
    Nokogiri::HTML(browser.response.body).at_css("textarea[name=body]").parent.at_css("input[name=visit_key]")["value"]
  end

  test "company and browser binding, exact pair and irreversible end of visitor access" do
    a, b = users(:one), users(:two)
    first, second = address(a), address(b)
    left, right = open_session, open_session
    key = enter(left, first)
    other = enter(right, first)
    different = enter(left, second)
    assert_no_difference ["AiUsageReservation.count", "AiDialogueConsentEvent.count"] do
      [[left, first, key, "Morning delivery?"], [right, first, other, "Is pickup allowed?"],
        [left, second, different, "Can I move my class?"]].each do |browser, url, token, question|
        browser.post url, params: {visit_key: token, body: question, room_id: 1, user_id: a.id, ai_assisted: true}
        assert_equal 303, browser.response.status
      end
    end
    visits = GuestVisit.where(key_digest: [key, other, different])
    assert_equal 3, visits.distinct.count(:room_id)
    visit = visits.find_by!(key_digest: key)
    assert_equal a.id, visit.operator_id
    assert_not visit.room.accessible_to?(b)
    assert_not visit.visitor.active_for_authentication?
    assert_not PilotCohortAccess.new.people(User.all, actor: b).exists?(visit.visitor_id)
    assert_equal [visit.visitor_id, "manual"], visit.room.messages.pick(:user_id, :origin)
    right.get first + ".json", headers: {"X-Visit-Key" => key}
    assert_equal 404, right.response.status
    left.get second + ".json", headers: {"X-Visit-Key" => key}
    assert_equal 404, left.response.status
    left.get first + ".json", headers: {"X-Visit-Key" => key}
    assert_equal [[true, "Morning delivery?"]], left.response.parsed_body.fetch("lines")
    old = left.cookies["guest_chat_#{a.id}"]
    assert old.present?
    left.delete first, params: {visit_key: key}
    assert_equal 303, left.response.status
    assert visit.reload.revoked_at
    left.cookies["guest_chat_#{a.id}"] = old
    left.get first + ".json", headers: {"X-Visit-Key" => key}
    assert_equal 404, left.response.status
    assert_no_difference "Message.count" do
      left.post first, params: {visit_key: key, body: "Replay"}
      assert_equal 404, left.response.status
    end
    visit = visits.find_by!(key_digest: other)
    visit.room.participants.find_by!(user: a).destroy!
    right.get first + ".json", headers: {"X-Visit-Key" => other}
    assert_equal 404, right.response.status
    travel 3.hours do
      left.get second + ".json", headers: {"X-Visit-Key" => different}
      assert_equal 404, left.response.status
    end
  end

  test "invalid input and throttled requests cannot provision rooms" do
    path = address(users(:one))
    browser = open_session
    key = enter(browser, path)
    assert_no_difference ["User.count", "Room.count", "Message.count"] do
      12.times do
        browser.post path, params: {visit_key: key, body: "x" * 1001}
        assert_equal 422, browser.response.status
      end
      browser.post path, params: {visit_key: key, body: "One more"}
      assert_equal 429, browser.response.status
    end
  end
end
