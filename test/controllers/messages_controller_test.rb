require "test_helper"

class MessagesControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ActiveSupport::Testing::TimeHelpers


  test "client proposal message shows safe formatting without rendering malicious HTML" do
    room = rooms(:one)
    raw = "**Client Proposal Outline**\n\n**Problem**\nPOST /orders returns HTTP 422. [M29][M30]\n\n**Work**\n- Inspect \x60Order\x60 validations\n- Review Strong Parameters\n\n<script>alert(1)</script>"
    message = room.messages.create!(user: users(:one), body: raw)
    sign_in users(:one)

    get room_path(room)
    assert_response :success
    assert_select "#message_#{message.id} .sd-message-rich strong", text: "Client Proposal Outline"
    assert_select "#message_#{message.id} .sd-message-rich ul li", count: 2
    assert_select "#message_#{message.id} .sd-message-rich code", text: "Order"
    assert_select "#message_#{message.id} .sd-message-source-ref", text: "[M29]"
    assert_select "#message_#{message.id} script", count: 0
    assert_select "#message_#{message.id} .sd-message-rich a", count: 0
    assert_includes response.body, "&lt;script&gt;"
    assert_equal raw, message.reload.body
  end

  test "authenticated room member can catch up after a cursor without full page reload" do
    room = rooms(:one)
    sign_in users(:one)
    previous = room.messages.create!(user: users(:one), body: "Before sync")
    newest = room.messages.create!(user: users(:one), body: "Missing from stale tab")

    get sync_room_messages_path(room), params: { after_id: previous.id },
      headers: { "Accept" => "text/vnd.turbo-stream.html" }

    assert_response :success
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal newest.id.to_s, response.headers["X-Chat-Last-Id"]
    assert_select "turbo-stream[action=append][targets=?]", room.message_stream_target, count: 1
    assert_select "turbo-stream[action=append][target=messages-container]", count: 0
    assert_includes response.body, "Missing from stale tab"
    assert_not_includes response.body, "Before sync"
  end

  test "HTTP sync reconciles missed edits and deletes only within the authorized room" do
    room = rooms(:one)
    alice = users(:one)
    edited = room.messages.create!(user: alice, body: "Before sync revision")
    removed = room.messages.create!(user: alice, body: "Deleted while socket was down")
    unchanged = room.messages.create!(user: alice, body: "Do not rerender unchanged")

    original_edited = (edited.updated_at.to_r * 1_000_000).to_i
    original_removed = (removed.updated_at.to_r * 1_000_000).to_i
    original_unchanged = (unchanged.updated_at.to_r * 1_000_000).to_i
    edited.update!(body: "Edited while disconnected", updated_at: edited.updated_at + 1.second)
    removed.destroy!

    sign_in alice
    get sync_room_messages_path(room), params: {
      after_id: unchanged.id,
      recheck: "#{edited.id}:#{original_edited},#{removed.id}:#{original_removed},#{unchanged.id}:#{original_unchanged}"
    }
    assert_response :success
    assert_select "turbo-stream[action=replace][target=?]", "message_#{edited.id}", count: 1
    assert_select "turbo-stream[action=remove][targets=?]", "#{room.message_stream_target} > #message_#{removed.id}", count: 1
    assert_select "turbo-stream[action=replace][target=?]", "message_#{unchanged.id}", count: 0
    assert_select "turbo-stream[action=append][targets=?]", room.message_stream_target, count: 1
    assert_includes response.body, "Edited while disconnected"
    assert_not_includes response.body, "Before sync revision"
    assert_not_includes response.body, "Do not rerender unchanged"
    assert_equal "private, no-store", response.headers["Cache-Control"]
  end

  test "HTTP recheck caps input and never reveals messages from another room" do
    room = rooms(:one)
    alien = rooms(:two).messages.create!(user: users(:two), body: "Secret from another room")
    version = (alien.updated_at.to_r * 1_000_000).to_i
    sign_in users(:one)

    get sync_room_messages_path(room), params: { after_id: alien.id, recheck: "#{alien.id}:#{version}" }
    assert_response :success
    assert_select "turbo-stream[action=remove][targets=?]", "#{room.message_stream_target} > #message_#{alien.id}", count: 1
    assert_select "turbo-stream[action=remove][target=?]", "message_#{alien.id}", count: 0
    assert_not_includes response.body, alien.body

    invalid = [
      "-1:#{version}", "1:0", "1:#{version},1:#{version}",
      "1:#{version}," * 30 + "1:#{version}",
      "1:#{version};2:#{version}",
      "x" * 1_201
    ]
    invalid.each do |recheck|
      get sync_room_messages_path(room), params: { after_id: 0, recheck: recheck }
      assert_response :bad_request
    end
  end


  test "HTTP recovery notices reaction additions and removal of older reaction" do
    room = rooms(:one)
    alice, bob = users(:one), users(:two)
    room.joinables.find_or_create_by!(user: bob)
    message = room.messages.create!(user: alice, body: "Reaction sync")
    before_reaction = (message.updated_at.to_r * 1_000_000).to_i
    now = Time.current

    first = nil
    travel_to(now + 1.minute) { first = message.message_reactions.create!(user: alice, emoji: "👍") }
    after_first = (message.reload.updated_at.to_r * 1_000_000).to_i
    assert_operator after_first, :>, before_reaction
    sign_in alice
    get sync_room_messages_path(room), params: {
      after_id: message.id, recheck: "#{message.id}:#{before_reaction}"
    }
    assert_response :success
    assert_select "turbo-stream[action=replace][target=?]", "message_#{message.id}", count: 1
    assert_includes response.body, "Remove 👍 reaction"

    travel_to(now + 2.minutes) { message.message_reactions.create!(user: bob, emoji: "🔥") }
    with_both = (message.reload.updated_at.to_r * 1_000_000).to_i
    assert_operator with_both, :>, after_first
    # max(reactions.created_at) alone would not advance when removing the older reaction.
    travel_to(now + 3.minutes) { first.destroy! }
    after_removal = (message.reload.updated_at.to_r * 1_000_000).to_i
    assert_operator after_removal, :>, with_both
    get sync_room_messages_path(room), params: {
      after_id: message.id, recheck: "#{message.id}:#{with_both}"
    }
    assert_response :success
    assert_select "turbo-stream[action=replace][target=?]", "message_#{message.id}", count: 1
    assert_includes response.body, "React 🔥"
    assert_not_includes response.body, "Remove 👍 reaction"
  end

  test "reaction changes atomically advance HTTP version even with a repeated or older clock" do
    room = rooms(:one)
    alice, bob = users(:one), users(:two)
    room.joinables.find_or_create_by!(user: bob)
    message = room.messages.create!(user: alice, body: "Review the order validation before agreeing to delivery.")
    # Simulate a persisted timestamp ahead of both application and DB clocks.
    # Every change must advance it, never regress to the wall clock.
    message.update_columns(updated_at: 1.day.from_now)
    version = -> { (message.reload.updated_at.to_r * 1_000_000).to_i }
    initial = version.call

    MessageReaction.transaction(requires_new: true) do
      message.message_reactions.create!(user: alice, emoji: "👍")
      assert_operator version.call, :>, initial
      raise ActiveRecord::Rollback
    end
    assert_equal initial, version.call
    assert_empty message.message_reactions.reload

    first = message.message_reactions.create!(user: alice, emoji: "👍")
    added = version.call
    assert_operator added, :>, initial
    message.message_reactions.create_or_find_by!(user: alice, emoji: "👍")
    assert_equal added, version.call, "duplicate reaction must not advance version"

    sign_in alice
    get sync_room_messages_path(room), params: { after_id: message.id, recheck: "#{message.id}:#{initial}" }
    assert_response :success
    assert_select "turbo-stream[action=replace][target=?]", "message_#{message.id}", count: 1
    assert_includes response.body, "Remove 👍 reaction"

    message.message_reactions.create!(user: bob, emoji: "🔥")
    both = version.call
    assert_operator both, :>, added
    first.destroy!
    assert_operator version.call, :>, both
    get sync_room_messages_path(room), params: { after_id: message.id, recheck: "#{message.id}:#{both}" }
    assert_response :success
    assert_select "turbo-stream[action=replace][target=?]", "message_#{message.id}", count: 1
    assert_includes response.body, "React 🔥"
    assert_not_includes response.body, "Remove 👍 reaction"
    assert_equal "Review the order validation before agreeing to delivery.", message.reload.body
  end

  test "private-room sync refuses unrelated users and guests" do
    room = Room.create_private_room([users(:one), users(:two)],
      "private_#{[users(:one).id, users(:two).id].sort.join('_')}")
    room.messages.create!(user: users(:one), body: "Secret for members")
    outsider = User.create!(email: "outsider-sync@example.test", password: "secure-password-123")

    get sync_room_messages_path(room), params: { after_id: 0 }
    assert_redirected_to new_user_session_path

    sign_in outsider
    get sync_room_messages_path(room), params: { after_id: 0 }
    assert_response :forbidden
    assert_not_includes response.body, "Secret for members"
  end

  test "message-sync cursor rejects malformed values" do
    sign_in users(:one)
    get sync_room_messages_path(rooms(:one)), params: { after_id: "-123" }
    assert_response :bad_request
  end


  test "AI arrow persists the AI version and server-verified modification marker" do
    room = rooms(:one)
    actor = users(:one)
    ai_source = "The document has been reviewed."
    edited_ai = "The document has been reviewed and approved."
    proof = AiWorkspace::DraftProvenance.issue(
      actor: actor, room: room, source_text: ai_source)
    sign_in actor
    assert_difference "Message.count", 1 do
      post room_messages_path(room), params: { message: {
        body: "I has reviewed document.",
        send_variant: "ai", ai_body: edited_ai, ai_source: ai_source, ai_proof: proof
      }}
    end
    assert_redirected_to room_path(room)
    message = room.messages.order(:id).last
    assert_equal edited_ai, message.body
    assert message.ai_assisted?
    assert_equal "ai_edited", message.origin
    get room_path(room)
    assert_select "#message_#{message.id} .sd-message-origin-mark[data-message-origin=ai_edited][role=img][aria-label=?]",
      I18n.t("ui.chat_messages.origin.ai_edited"), count: 1
  end

  test "AI arrow retains reply target and attachments through ordinary message validation" do
    room = rooms(:one)
    actor = users(:one)
    parent = room.messages.create!(user: actor, body: "Parent for AI response")
    source = "AI helped improve this answer."
    proof = AiWorkspace::DraftProvenance.issue(actor: actor, room: room, source_text: source)
    sign_in actor
    assert_difference "Message.count", 1 do
      post room_messages_path(room), params: {message: {
        body: "My original answer", send_variant: "ai",
        ai_body: source, ai_source: source, ai_proof: proof,
        reply_to_id: parent.id,
        attachments: [fixture_file_upload("upload_note.txt", "text/plain")]
      }}
    end
    assert_redirected_to room_path(room)
    message = room.messages.order(:id).last
    assert_equal source, message.body
    assert_equal parent.id, message.reply_to_id
    assert_equal 1, message.attachments.count
    assert message.ai_assisted?
    assert_equal "ai_edited", message.origin
  end

  test "ordinary arrow always sends manual content and ignores forged AI fields" do
    room = rooms(:one)
    actor = users(:one)
    sign_in actor
    assert_difference "Message.count", 1 do
      post room_messages_path(room), params: { message: {
        body: "Manual text stays manual", ai_assisted: true,
        origin: "ai_generated",
        ai_body: "Forged AI text", ai_proof: "fake", ai_source: "fake"
      }}
    end
    message = room.messages.order(:id).last
    assert_equal "Manual text stays manual", message.body
    assert_not message.ai_assisted?
    assert_equal "manual", message.origin
  end

  test "signed v2 own-draft send persists edited origin through a later manual edit" do
    room = rooms(:one)
    actor = users(:one)
    source = "Proposed wording from Beautify."
    proof = AiWorkspace::DraftProvenance.issue(
      actor: actor, room: room, source_text: source, workflow: "own_draft_edit")
    sign_in actor

    assert_difference "Message.count", 1 do
      post room_messages_path(room), params: { message: {
        body: "My original draft", send_variant: "ai",
        ai_body: "Final edited AI wording.", ai_source: source,
        ai_proof: proof, origin: "manual", ai_assisted: false
      } }
    end
    message = room.messages.order(:id).last
    assert_equal "ai_edited", message.origin
    assert message.ai_assisted?
    assert_equal "Final edited AI wording.", message.body

    patch room_message_path(room, message), params: {
      message: { body: "A further correction", origin: "manual", ai_assisted: false }
    }
    assert_redirected_to room_path(room)
    assert_equal "A further correction", message.reload.body
    assert_equal "ai_edited", message.origin
    assert message.ai_assisted?
  end

  test "AI arrow never falls back to manual Send if proof is invalid or expired" do
    room = rooms(:one)
    actor = users(:one)
    source = "Updated AI suggestion"
    valid_token = AiWorkspace::DraftProvenance.issue(actor: actor, room: room, source_text: source)
    sign_in actor
    [nil, "bogus", valid_token.reverse].each do |bad|
      assert_no_difference "Message.count" do
        post room_messages_path(room), params: {
          message: { body: "Manual not sent", send_variant: "ai",
            ai_body: source, ai_source: source, ai_proof: bad }
        }, headers: {"Accept" => "text/vnd.turbo-stream.html"}
      end
      assert_response :unprocessable_entity
      assert_match(/no message sent/i, response.body)
    end
    travel_to 31.minutes.from_now do
      assert_no_difference "Message.count" do
        post room_messages_path(room), params: {message: {body: "Manual not sent",
          send_variant: "ai", ai_body: source, ai_source: source, ai_proof: valid_token}},
          headers: {"Accept" => "text/vnd.turbo-stream.html"}
      end
      assert_response :unprocessable_entity
    end
  end

  test "AI provenance cannot be replayed across users or rooms" do
    room = rooms(:one)
    other = rooms(:two)
    alice = users(:one)
    source = "AI-authored text"
    proof = AiWorkspace::DraftProvenance.issue(actor: alice, room: room, source_text: source)
    sign_in alice
    assert_no_difference "Message.count" do
      post room_messages_path(other), params: { message: {
        body: "original", send_variant: "ai", ai_body: source + ".",
        ai_source: source, ai_proof: proof
      }}, headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
    assert_response :unprocessable_entity if other.accessible_to?(alice)
    sign_out alice
    sign_in users(:two)
    assert_no_difference "Message.count" do
      post room_messages_path(room), params: { message: {
        body: "original", send_variant: "ai", ai_body: source + ".",
        ai_source: source, ai_proof: proof
      }}, headers: {"Accept" => "text/vnd.turbo-stream.html"}
    end
    assert_response :unprocessable_entity if room.accessible_to?(users(:two))
  end

  test "member replies to an authorized message in the same room" do
    room = rooms(:one)
    parent = room.messages.create!(user: users(:one), body: "Quote me")
    sign_in users(:one)
    assert_difference "Message.count", 1 do
      post room_messages_path(room), params: {
        message: { body: "My reply", reply_to_id: parent.id }
      }
    end
    assert_redirected_to room_path(room)
    assert_equal parent.id, Message.order(:id).last.reply_to_id
  end

  test "reply quote links to an authorized focus window, not an unloaded fragment" do
    alice = users(:one)
    room = rooms(:one)
    original = room.messages.create!(user: alice, body: "Context far back in history")
    12.times { |i| room.messages.create!(user: alice, body: "Intermediate message #{i}") }
    reply = room.messages.create!(user: alice, body: "Later reply", reply_to: original)
    sign_in alice

    get room_path(room)
    assert_response :success
    assert_select "#message_#{reply.id} a.message-quote-link[href=?]",
      room_path(room, focus: original.id), text: /Context far back in history/
    assert_select "#message_#{original.id}", count: 0

    get room_path(room, focus: original.id)
    assert_response :success
    assert_select "#message_#{original.id}", count: 1
    assert_select ".message-focus-banner", text: /Viewing an older message/
  end

  test "outsider cannot use a reply focus URL to view another pair's private messages" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    original = room.messages.create!(user: alice, body: "Private quote target")
    outsider = User.create!(email: "quote-outsider@example.test", password: "secure-password-123")
    sign_in outsider

    get room_path(room, focus: original.id)
    assert_response :forbidden
    assert_not_includes response.body, original.body
  end

  test "reply target from a different room is rejected without exposing it" do
    parent = rooms(:two).messages.create!(user: users(:two), body: "Secret room content")
    sign_in users(:one)
    assert_no_difference "Message.count" do
      post room_messages_path(rooms(:one)), params: {
        message: { body: "Try cross-room reply", reply_to_id: parent.id }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
    end
    assert_response :unprocessable_entity
    assert_not_includes response.body, parent.body
  end

  test "member may create a message and cannot spoof the author" do
    sign_in users(:one)
    assert_difference "Message.count", 1 do
      post room_messages_path(rooms(:one)), params: {
        message: { body: "Server owned identity", user_id: users(:two).id }
      }
    end
    assert_redirected_to room_path(rooms(:one))
    assert_equal users(:one).id, Message.order(:id).last.user_id
  end

  test "message bursts return 429 before persisting excess messages" do
    # Fixed-window throttles intentionally reset at minute boundaries.
    # Freeze time inside one window so this regression is not dependent
    # on the CI clock rolling from xx:59 to xx:00 mid-loop.
    travel_to Time.utc(2026, 11, 4, 10, 0, 30) do
      sign_in users(:one)
      30.times do |i|
        post room_messages_path(rooms(:one)), params: { message: { body: "rate test #{i}" } }
        assert_redirected_to room_path(rooms(:one))
      end

      assert_no_difference "Message.count" do
        post room_messages_path(rooms(:one)), params: { message: { body: "over limit" } }
      end
      assert_response :too_many_requests
      assert_equal "60", response.headers["Retry-After"]
    end
  end

  test "member can upload an ordinary UTF-8 text attachment" do
    sign_in users(:one)
    assert_difference "Message.count", 1 do
      post room_messages_path(rooms(:one)), params: {
        message: { body: "Attached note", attachments: [fixture_file_upload("upload_note.txt", "text/plain")] }
      }
    end
    assert_redirected_to room_path(rooms(:one))
    assert_equal 1, Message.order(:id).last.attachments.count
  end

  test "member can upload and privately download a Markdown document" do
    sign_in users(:one)
    assert_difference "Message.count", 1 do
      post room_messages_path(rooms(:one)), params: {
        message: {
          body: "Private Markdown document",
          attachments: [fixture_file_upload("upload_note.md", "text/plain")]
        }
      }
    end

    assert_redirected_to room_path(rooms(:one))
    message = Message.order(:id).last
    assert_equal 1, message.attachments.count
    attachment = message.attachments.first
    assert_includes Message::ALLOWED_CONTENT_TYPES, attachment.blob.content_type
    assert_equal "upload_note.md", attachment.filename.to_s

    get chat_attachment_path(attachment)
    assert_response :success
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    assert_match(/attachment/i, response.headers["Content-Disposition"])
  end

  test "rejects html bytes falsely claimed to be a PNG" do
    sign_in users(:one)
    assert_no_difference "Message.count" do
      post room_messages_path(rooms(:one)), params: {
        message: { body: "Unsafe upload", attachments: [fixture_file_upload("upload_spoofed.html", "image/png")] }
      }
    end
    assert_redirected_to room_path(rooms(:one))
    assert_match(/content does not match|type is not allowed/, flash[:alert])
  end

  test "Turbo rejection returns the exact safe attachment validation reason" do
    sign_in users(:one)
    assert_no_difference "Message.count" do
      post room_messages_path(rooms(:one)), params: {
        message: { body: "Unsent draft", attachments: [fixture_file_upload("upload_spoofed.html", "image/png")] }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
    end
    assert_response :unprocessable_entity
    assert_match(/Attachment content does not match its declared type/, response.body)
    assert_includes response.body, "upload_spoofed.html"
    assert_match(/text\/plain/i, response.media_type)
  end

  test "Turbo model rejection explains a blank message without leaking internal details" do
    sign_in users(:one)
    assert_no_difference "Message.count" do
      post room_messages_path(rooms(:one)), params: {
        message: { body: "" }
      }, headers: { "Accept" => "text/vnd.turbo-stream.html" }
    end
    assert_response :unprocessable_entity
    assert_match(/Message cannot be blank/, response.body)
    assert_match(/text\/plain/i, response.media_type)
  end

  test "rejects uninspected signed-blob direct uploads" do
    sign_in users(:one)
    blob = ActiveStorage::Blob.create_and_upload!(
      io: StringIO.new("some note"), filename: "note.txt", content_type: "text/plain"
    )
    assert_no_difference "Message.count" do
      post room_messages_path(rooms(:one)), params: {
        message: { body: "Uninspected file", attachments: [blob.signed_id] }
      }
    end
    assert_redirected_to room_path(rooms(:one))
    assert_match(/Direct uploads are not supported/, flash[:alert])
  end

  test "third party cannot write to private room even by direct id" do
    room = Room.create!(name: "direct-id-private", is_private: true)
    room.participants.create!(user: users(:two))
    sign_in users(:one)
    assert_no_difference "Message.count" do
      post room_messages_path(room), params: { message: { body: "intrusion" } }
    end
    assert_response :forbidden
  end
  test "personal AI OFF does not prevent ordinary human Send" do
    actor = users(:one)
    room = rooms(:one)
    AiWorkspace::PersonalEnablement.write(actor: actor, enabled: false, expected_revision: 0)
    sign_in actor
    assert_difference "Message.count", 1 do
      post room_messages_path(room), params: { message: { body: "Manual message while AI is off." } }
    end
    assert_redirected_to room_path(room)
    message = room.messages.find_by!(body: "Manual message while AI is off.")
    assert_equal actor.id, message.user_id
    refute message.ai_assisted?
  end
end
