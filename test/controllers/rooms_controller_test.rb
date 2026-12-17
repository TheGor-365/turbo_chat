require "test_helper"

class RoomsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test "room switcher lists only current memberships independent of inbox filters" do
    alice, bob = users(:one), users(:two)
    dm = Room.create_private_room([alice, bob], "private_#{[alice.id, bob.id].sort.join('_')}")
    group = Room.create!(name: "Switcher authorized group", kind: "private_group", is_private: true, owner: bob)
    group.participants.create!(user: bob, group_role: "owner")
    membership = group.participants.create!(user: alice, group_role: "member")
    hidden = Room.create!(name: "Switcher hidden group", kind: "private_group", is_private: true, owner: bob)
    hidden.participants.create!(user: bob, group_role: "owner")
    # A wrong membership type must never grant access.
    hidden.joinables.create!(user: alice)
    discoverable = Room.create!(name: "Switcher public not joined")
    discoverable.participants.create!(user: alice)
    joined = Room.create!(name: "Switcher public joined")
    joined.joinables.create!(user: alice)

    sign_in alice
    assert_no_difference ["Message.count", "AiUsageReservation.count", "ConversationReadState.count"] do
      get switcher_rooms_path, params: { visibility: "private", inbox: "unread", current_id: dm.id }
      assert_response :success
      assert_match(/private/, response.headers["Cache-Control"])
      assert_match(/no-store/, response.headers["Cache-Control"])
      payload = JSON.parse(response.body)
      assert_equal({ "id" => dm.id, "label" => bob.chat_label, "path" => room_path(dm) }, payload.fetch("current"))
      assert_equal [group.id], payload.fetch("rooms").map { |row| row.fetch("id") }
      assert_not_includes response.body, dm.name
      assert_not_includes response.body, hidden.name
      assert_not_includes response.body, bob.email

      get switcher_rooms_path, params: { visibility: "public", inbox: "unread", current_id: hidden.id }
      assert_response :success
      payload = JSON.parse(response.body)
      assert_nil payload.fetch("current")
      assert_equal [rooms(:one).id, joined.id].sort, payload.fetch("rooms").map { |row| row.fetch("id") }.sort
      assert_not_includes response.body, discoverable.name
      assert_not_includes response.body, hidden.name

      membership.destroy!
      get switcher_rooms_path, params: { visibility: "private", current_id: group.id }
      assert_response :success
      payload = JSON.parse(response.body)
      assert_nil payload.fetch("current")
      assert_equal [dm.id], payload.fetch("rooms").map { |row| row.fetch("id") }
      assert_not_includes response.body, group.name
      get room_path(group)
      assert_response :forbidden
    end
  end

  test "room switcher pages beyond inbox cap and pins authorized current room without duplication" do
    alice = users(:one)
    joined = 53.times.map do |index|
      room = Room.create!(name: "Switcher page #{index}")
      room.joinables.create!(user: alice)
      room
    end
    sign_in alice
    expected = ([rooms(:one).id] + joined.map(&:id)).sort
    current_id = expected.last
    get switcher_rooms_path, params: { visibility: "public", current_id: current_id }
    assert_response :success
    first = JSON.parse(response.body)
    assert_equal current_id, first.fetch("current").fetch("id")
    first_ids = first.fetch("rooms").map { |row| row.fetch("id") }
    assert_equal 50, first_ids.length
    assert_equal first_ids.last, first.fetch("next_after_id")
    get switcher_rooms_path, params: { visibility: "public", current_id: current_id, after_id: first.fetch("next_after_id") }
    assert_response :success
    second = JSON.parse(response.body)
    assert_equal current_id, second.fetch("current").fetch("id")
    assert_nil second.fetch("next_after_id")
    assert_equal expected, first_ids + second.fetch("rooms").map { |row| row.fetch("id") } + [current_id]
  end

  test "room switcher rejects anonymous and malformed requests" do
    get switcher_rooms_path, params: { visibility: "private" }
    assert_response :unauthorized
    sign_in users(:one)
    [{ visibility: "all" }, { visibility: "private", after_id: "-1" },
      { visibility: "public", current_id: ["1"] }].each do |query|
      get switcher_rooms_path, params: query
      assert_response :bad_request
    end
  end

  test "signed-in non-admin may create a public room without elevating privacy or ownership" do
    alice, bob = users(:one), users(:two)
    alice.update!(role: :user)
    sign_in alice

    get rooms_path, params: { space: "public" }
    assert_response :success
    assert_select "#sd-public-pane input[aria-describedby]", count: 0
    assert_select "#sd-public-pane input[aria-label='Public room name']", count: 0
    assert_select "#sd-public-pane input[placeholder='New public room…']", count: 1
    assert_select "#sd-public-pane button[aria-label='Create public room']", count: 1

    assert_difference({ "Room.count" => 1, "Joinable.count" => 1 }) do
      post rooms_path, params: { room: {
        name: "  Community   planning room  ", is_private: true,
        kind: "private_group", owner_id: bob.id
      } }
    end
    room = Room.find_by!(name: "Community planning room")
    assert_response :redirect
    assert_redirected_to room_path(room)
    assert room.public_room?
    assert_not room.is_private?
    assert_equal "public_room", room.kind
    assert_equal alice.id, room.owner_id
    assert room.accessible_to?(alice)
    assert_not room.accessible_to?(bob)
    assert_equal 0, room.participants.count
  end

  test "public room creation rejects invalid or duplicate names without changing rooms" do
    alice = users(:one)
    sign_in alice
    existing = Room.create!(name: "already-existing-public-room")
    assert_no_difference("Room.count") do
      post rooms_path, params: { room: { name: existing.name } }
    end
    assert_response :unprocessable_entity
    assert_select "#new-room-errors", text: /could not create public room/i

    assert_no_difference("Room.count") do
      post rooms_path, params: { room: { name: "private_injected" } }
    end
    assert_response :unprocessable_entity
    assert_select "#new-room-errors", text: /could not create public room/i
  end

  test "public creation without session remains protected" do
    assert_no_difference("Room.count") do
      post rooms_path, params: { room: { name: "anonymous-public-room" } }
    end
    assert_redirected_to new_user_session_path
  end

  test "admins retain public room creation privileges" do
    admin = users(:one)
    admin.update!(role: :admin)
    sign_in admin

    assert_difference({ "Room.count" => 1, "Joinable.count" => 1 }) do
      post rooms_path, params: { room: { name: "admin-public-room", is_private: true } }
    end
    assert_response :redirect
    room = Room.find_by!(name: "admin-public-room")
    assert_not room.is_private?, "Clients must not forge a private room via public room creation"
    assert room.accessible_to?(admin)
  end

  test "admin create redirects back to the request host instead of configured localhost" do
    host! "127.0.0.1:3000"
    admin = users(:one)
    admin.update!(role: :admin)
    sign_in admin

    assert_difference({ "Room.count" => 1, "Joinable.count" => 1 }) do
      post rooms_path, params: { room: { name: "host-safe-admin-created-room" } }
    end

    room = Room.find_by!(name: "host-safe-admin-created-room")
    assert_redirected_to room_path(room)
    assert_equal "http://127.0.0.1:3000#{room_path(room)}", response.location
    assert room.accessible_to?(admin)
  end

  test "inbox always renders the full workspace even with a stale room Turbo Frame header" do
    member = users(:one)
    room = rooms(:one)
    sign_in member

    # Sidebar forms are nested inside a room Turbo Frame. The old Leave flow
    # leaked its frame header onto GET /rooms and selected the message-history
    # variant, which crashed because index never assigns @pagy.
    get rooms_path, headers: { "Turbo-Frame" => "room_#{room.id}" }
    assert_response :success
    assert_select '#chatroom_container[data-chat-pane="inbox"]', count: 1
    assert_select "#empty-conversation", count: 1
    assert_select "#pager", count: 0
  end

  test "leaving a public room redirects to the inbox and its form performs a full navigation" do
    member = users(:one)
    room = rooms(:one)
    sign_in member

    get room_path(room)
    assert_response :success
    assert_select "#rooms form[action=?][data-turbo=false]", leave_room_path(room), count: 1

    delete leave_room_path(room), headers: { "Turbo-Frame" => "room_#{room.id}" }
    assert_response :see_other
    assert_redirected_to rooms_path
    assert_not room.accessible_to?(member)

    # Exercise the exact page that was broken in the owner's screenshot.
    get rooms_path, headers: { "Turbo-Frame" => "room_#{room.id}" }
    assert_response :success
    assert_select "#empty-conversation", count: 1
    assert_select "#rooms a[href=?]", room_path(room), count: 0
  end

  test "room directory renders safely for an account without an uploaded avatar" do
    user = User.create!(email: "no-avatar-room@example.test", password: "testing-secure-password-123")
    assert_not user.avatar.attached?
    sign_in user

    get rooms_path

    assert_response :success
    assert_select 'a.sd-nav__settings[aria-label="Profile & settings"]', count: 1
    assert_select '.sd-sidebar-self__avatar-link [data-profile-initial-user-id]', text: user.chat_label.first.upcase
    assert_select 'nav .sd-nav__identity', count: 0
    assert_select 'img[src^="/user-avatars/"]', count: 0
  end

  test "private room renders participants with attached avatars through the authenticated route" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    png = Base64.decode64(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAOb+jHcAAAAASUVORK5CYII="
    )
    bob.avatar.attach(io: StringIO.new(png),
      filename: "test-avatar.png", content_type: "image/png")
    assert bob.avatar.attached?

    sign_in alice
    get room_path(room, ui_locale: :en)

    assert_response :success
    # The recipient/room metadata was removed from AI settings. Avatar
    # identity remains available in the authenticated inbox, not duplicated
    # in the task sheet.
    assert_select "#ai-room-settings .sd-ai-room-context", count: 0
    assert_select "#ai-draft-panel .sd-ai-draft-context", count: 0
    assert_select "#direct-rooms .sd-direct-identity img.sd-direct-avatar[src=?]", user_avatar_path(bob)
    assert_select "#direct-rooms .sd-direct-identity > .sd-icon", count: 0
    assert_select ".sd-ai-plan-inspect-button svg.sd-icon", count: 1
  end

  test "public room directory displays joinable rooms without requiring a search" do
    jack = users(:one)
    available = Room.create!(name: "public-catalogue-available")
    joined = Room.create!(name: "public-catalogue-joined")
    joined.joinables.create!(user: jack)
    hidden = Room.create!(name: "public-catalogue-private", is_private: true)
    sign_in jack

    get rooms_path
    assert_response :success
    assert_select "#public-room-directory [aria-label='Public rooms available to join']", count: 1
    assert_select "#public-room-directory form[action=?][method=post]", join_room_path(available), count: 1
    assert_select "#public-room-directory button[aria-label=?]", "Join #{available.name}", text: "Join"
    assert_select "#public-room-directory form[action=?]", join_room_path(joined), count: 0
    assert_select "#public-room-directory", text: /#{Regexp.escape(hidden.name)}/, count: 0
    assert_select "#rooms a[href=?]", room_path(joined), count: 1
    assert_select "#public-room-directory a[href=?]", room_path(available), count: 0
  end

  test "public directory shows at most 12 rooms and can become a joined inbox room" do
    jack = users(:one)
    discovered = Room.create!(name: "aaa-public-browseable")
    14.times { |i| Room.create!(name: "catalogue-other-#{i.to_s.rjust(2, '0')}") }
    sign_in jack

    get rooms_path
    assert_response :success
    assert_select "#public-room-directory li", count: 12
    assert_select "#public-room-directory", text: /Showing 12 rooms/
    assert_select "#public-room-directory form[action=?]", join_room_path(discovered), count: 1

    post join_room_path(discovered)
    assert_redirected_to room_path(discovered)
    get rooms_path
    assert_response :success
    assert_select "#rooms a[href=?]", room_path(discovered), count: 1
    assert_select "#public-room-directory form[action=?]", join_room_path(discovered), count: 0

    get inbox_rooms_path, as: :json
    assert_response :success
    snapshot = JSON.parse(response.body)
    assert_kind_of String, snapshot.fetch("directory")
    assert_not_includes snapshot.fetch("directory"), join_room_path(discovered)
    assert_includes snapshot.fetch("public"), discovered.name
    assert_not_includes snapshot.fetch("directory"), "private_"
  end

  test "private-group name search returns current memberships only and treats wildcards literally" do
    alice, bob = users(:one), users(:two)
    one = Room.create!(name: "Circle_Lighthouse", kind: "private_group",
      is_private: true, owner: alice)
    one.participants.create!(user: alice, group_role: "owner")
    another = Room.create!(name: "Circle_Hidden", kind: "private_group",
      is_private: true, owner: bob)
    another.participants.create!(user: bob, group_role: "owner")
    public_room = Room.create!(name: "Circle_Lighthouse_Public")
    public_room.joinables.create!(user: alice)
    sign_in alice

    get rooms_path, params: { space: "private" }
    assert_response :success
    assert_select "#sd-private-pane input[aria-label='Search private rooms']", count: 1
    assert_select "#sd-public-pane input[aria-label='Search public rooms']", count: 1
    assert_select "#sd-private-pane button[aria-label='Create private group']", count: 1
    assert_select "#sd-private-pane input[aria-label='New private group name']", count: 1

    post search_rooms_path, params: { space: "private", name_search: "Lighthouse" },
      as: :turbo_stream
    assert_response :success
    assert_includes response.body, one.name
    assert_includes response.body, room_path(one)
    assert_not_includes response.body, another.name
    assert_not_includes response.body, public_room.name

    post search_rooms_path, params: { space: "private", name_search: "_Light" },
      as: :turbo_stream
    assert_response :success
    assert_includes response.body, one.name
    assert_not_includes response.body, another.name

    post search_rooms_path, params: { space: "private", name_search: "%_" },
      as: :turbo_stream
    assert_response :success
    assert_not_includes response.body, one.name

    post search_rooms_path, params: { space: "private", name_search: "x" },
      as: :turbo_stream
    assert_response :success
    assert_not_includes response.body, one.name

    sign_out alice
    sign_in bob
    post search_rooms_path, params: { space: "private", name_search: "Lighthouse" },
      as: :turbo_stream
    assert_response :success
    assert_not_includes response.body, one.name
    assert_not_includes response.body, room_path(one)
  end

  test "private search does not retain membership-only results after removal" do
    alice, bob = users(:one), users(:two)
    group = Room.create!(name: "Revoked Private Search Group",
      kind: "private_group", is_private: true, owner: alice)
    group.participants.create!(user: alice, group_role: "owner")
    membership = group.participants.create!(user: bob, group_role: "member")
    sign_in bob

    post search_rooms_path, params: { space: "private", name_search: "Revoked Private" },
      as: :turbo_stream
    assert_includes response.body, group.name

    membership.destroy!
    post search_rooms_path, params: { space: "private", name_search: "Revoked Private" },
      as: :turbo_stream
    assert_response :success
    assert_not_includes response.body, group.name
    assert_not_includes response.body, room_path(group)
  end

  test "public room discovery escapes wildcards and hides joined and private rooms" do
    alice = users(:one)
    visible = Room.create!(name: "literal-%_room")
    joined = Room.create!(name: "joined-%_room")
    joined.joinables.create!(user: alice)
    Room.create!(name: "hidden-%_room", is_private: true)
    Room.create!(name: "ordinary-room")
    sign_in alice

    post search_rooms_path, params: { name_search: "%_" }, as: :turbo_stream
    assert_response :success
    assert_includes response.body, visible.name
    assert_not_includes response.body, joined.name
    assert_not_includes response.body, "hidden-%_room"
    assert_not_includes response.body, "ordinary-room"
  end

  test "joined room remains in sidebar with an explicit Leave action and a truthful search empty state" do
    member = users(:one)
    room = Room.create!(name: "visible joined public lounge")
    room.joinables.create!(user: member)
    sign_in member

    get rooms_path
    assert_response :success
    assert_select "#rooms a[href=?]", room_path(room), count: 1
    assert_select "#rooms form[action=?] button[aria-label=?] svg[aria-hidden=true]", leave_room_path(room), "Leave #{room.name}", count: 1

    post search_rooms_path, params: { name_search: room.name }, as: :turbo_stream
    assert_response :success
    assert_not_includes response.body, "Join #{room.name}"
    assert_includes response.body, "No other public rooms match"
    assert_includes CGI.unescapeHTML(response.body), "Rooms you\'ve joined"
  end

  test "room search offers Join instead of a forbidden direct navigation" do
    room = Room.create!(name: "community-demo-public")
    sign_in users(:one)

    post search_rooms_path, params: { name_search: "community-demo" }, as: :turbo_stream
    assert_response :success
    assert_select "form[action=?][method=post]", join_room_path(room), count: 1
    assert_select "a[href=?]", room_path(room), count: 0
    assert_includes response.body, room.name
  end

  test "join redirects safely on 127.0.0.1 and is idempotent" do
    host! "127.0.0.1:3000"
    room = Room.create!(name: "host-safe-public-room")
    user = users(:one)
    sign_in user

    assert_not room.accessible_to?(user)
    assert_difference "Joinable.count", 1 do
      post join_room_path(room)
    end
    assert_redirected_to room_path(room)
    assert_equal "http://127.0.0.1:3000#{room_path(room)}", response.location
    assert room.accessible_to?(user)

    get room_path(room)
    assert_response :success

    assert_no_difference "Joinable.count" do
      post join_room_path(room)
    end
    assert_redirected_to room_path(room)
  end

  test "first public join keeps existing history visible without inventing unread messages" do
    alice, bob = users(:one), users(:two)
    room = Room.create!(name: "first-join-unread-boundary")
    room.joinables.create!(user: bob)
    historical = room.messages.create!(user: bob, body: "Before Alice joined")
    sign_in alice

    assert_difference({ "Joinable.count" => 1, "ConversationReadState.count" => 1 }) do
      post join_room_path(room)
    end
    assert_redirected_to room_path(room)
    assert_equal historical.id,
      ConversationReadState.find_by!(room: room, user: alice).last_read_message_id

    get room_path(room)
    assert_response :success
    assert_select "#messages-container", text: /Before Alice joined/

    get rooms_path
    assert_response :success
    assert_select "#rooms [data-unread-room-id='#{room.id}']", count: 0

    incoming = room.messages.create!(user: bob, body: "After Alice joined")
    note = Notification.find_by!(user: alice, room: room, message: incoming)
    assert_nil note.read_at
    get rooms_path
    assert_select "#rooms [data-unread-room-id='#{room.id}']", text: "1"

    assert_no_difference({ "Joinable.count" => 0, "ConversationReadState.count" => 0 }) do
      post join_room_path(room)
    end
    assert_equal historical.id,
      ConversationReadState.find_by!(room: room, user: alice).last_read_message_id
    assert_nil note.reload.read_at, "Idempotent Join must not swallow new unread messages"
    get rooms_path
    assert_select "#rooms [data-unread-room-id='#{room.id}']", text: "1"
  end

  test "rejoining a public room does not resurrect old alerts or count messages sent during absence" do
    alice, bob = users(:one), users(:two)
    room = Room.create!(name: "rejoin-unread-boundary")
    room.joinables.create!(user: bob)
    sign_in alice
    post join_room_path(room)
    assert_redirected_to room_path(room)

    while_joined = room.messages.create!(user: bob, body: "Before Alice left")
    old_note = Notification.find_by!(user: alice, message: while_joined)
    assert_nil old_note.read_at

    delete leave_room_path(room)
    assert_redirected_to rooms_path
    assert_not room.accessible_to?(alice)

    missed = room.messages.create!(user: bob, body: "While Alice was away")
    assert_nil Notification.find_by(user: alice, message: missed)

    post join_room_path(room)
    assert_redirected_to room_path(room)
    assert room.accessible_to?(alice)
    assert_equal missed.id,
      ConversationReadState.find_by!(room: room, user: alice).last_read_message_id
    assert_not_nil old_note.reload.read_at, "Old alerts must not reappear as unread"

    get rooms_path
    assert_response :success
    assert_select "#rooms [data-unread-room-id='#{room.id}']", count: 0
    assert_equal 0, Notification.visible_to(alice).unread.where(room: room).count

    after_rejoin = room.messages.create!(user: bob, body: "After Alice returned")
    assert_nil Notification.find_by!(user: alice, message: after_rejoin).read_at
    get rooms_path
    assert_select "#rooms [data-unread-room-id='#{room.id}']", text: "1"
    assert_equal 1, Notification.visible_to(alice).unread.where(room: room).count
  end

  test "member can join discovered public room and leave without deleting the room" do
    room = Room.create!(name: "join-leave-public")
    user = users(:one)
    sign_in user

    assert_not room.accessible_to?(user)
    get room_path(room)
    assert_response :forbidden

    assert_difference "Joinable.count", 1 do
      post join_room_path(room)
    end
    assert_redirected_to room_path(room)
    assert room.accessible_to?(user)

    get room_path(room)
    assert_response :success
    assert_select "#single_room", count: 1

    assert_no_difference "Room.count" do
      delete leave_room_path(room)
    end
    assert_redirected_to rooms_path
    assert_not room.accessible_to?(user)

    get room_path(room)
    assert_response :forbidden
    post join_room_path(room)
    assert_redirected_to room_path(room)
    assert room.accessible_to?(user)
  end

  test "public room discovery requires at least two characters and caps results" do
    sign_in users(:one)
    25.times { |i| Room.create!(name: "limit-#{i.to_s.rjust(2, '0')}-public") }

    post search_rooms_path, params: { name_search: "limit-" }, as: :turbo_stream
    assert_response :success
    assert_equal 20, response.body.scan("room_list_item").length

    post search_rooms_path, params: { name_search: "l" }, as: :turbo_stream
    assert_response :success
    assert_not_includes response.body, "limit-00-public"

    post search_rooms_path, params: { name_search: "l" * 61 }, as: :turbo_stream
    assert_response :success
    assert_not_includes response.body, "limit-00-public"
  end

  test "people discovery is search-only while an existing private chat appears once in the inbox" do
    alice, bob = users(:one), users(:two)
    dm = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    sign_in alice

    get rooms_path
    assert_response :success
    assert_select "#users .sd-user-item", count: 0
    assert_select "#direct-rooms a[href=?]", room_path(dm), text: /#{Regexp.escape(bob.chat_label)}/
    assert_select "#direct-rooms", text: /Direct/, count: 0
    assert_select ".sd-people-search.sd-directory-search", count: 1
    assert_select "#room_search_form.sd-directory-search", count: 1
    assert_select "input[aria-label='Search public rooms']", count: 1

    get rooms_path, params: { people: bob.chat_label }
    assert_response :success
    assert_select "#users .sd-user-item", text: /#{Regexp.escape(bob.chat_label)}/, count: 1
    assert_select "#direct-rooms a[href=?]", room_path(dm), count: 1
  end

  test "a filtered inbox does not repeat redundant no-unread sentences" do
    sign_in users(:one)
    get rooms_path, params: { inbox: "unread" }
    assert_response :success
    assert_select "#inbox-filters [aria-current=page]", text: "Unread", count: 1
    assert_not_includes response.body, "No unread public rooms."
    assert_not_includes response.body, "No unread direct messages."
    assert_not_includes response.body, "You haven't joined any public rooms."
  end

  test "people directory searches display names only and never indexes email" do
    alice = users(:one)
    named = User.create!(email: "private-login-needle@example.test",
      password: "testing-secure-password-123", display_name: "Olive Garden")
    other = User.create!(email: "other-needle@example.test",
      password: "testing-secure-password-123", display_name: "Silver Meadow")
    sign_in alice

    get rooms_path, params: { people: "Olive" }
    assert_response :success
    assert_select '#users [data-profile-label-user-id=?]', named.id.to_s, count: 1
    assert_select '#users [data-profile-label-user-id=?]', other.id.to_s, count: 0
    assert_not_includes response.body, named.email

    get rooms_path, params: { people: "private-login-needle" }
    assert_response :success
    assert_select '#users .sd-user-item', count: 0
    assert_select '#users [role=status]', text: /No matching people/

    get rooms_path, params: { people: "O" }
    assert_response :success
    assert_select '#users .sd-user-item', count: 0

    get rooms_path, params: { people: "Olive" * 12 }
    assert_response :success
    assert_select '#users .sd-user-item', count: 0
  end

  test "people directory limits results and treats SQL wildcards literally" do
    alice = users(:one)
    24.times do |i|
      User.create!(email: "directory-#{i}@example.test",
        password: "testing-secure-password-123",
        display_name: "Directory Person #{i}")
    end
    User.create!(email: "wildcard-public@example.test",
      password: "testing-secure-password-123", display_name: "Literal_100")
    sign_in alice

    get rooms_path, params: { people: "Directory" }
    assert_response :success
    assert_select '#users .sd-user-item', count: 20

    get rooms_path, params: { people: "_1" }
    assert_response :success
    assert_select '#users .sd-user-item', count: 1
    assert_select '#users .sd-user-item', text: /Literal_100/
  end

  test "participant can find a private conversation from rooms after reopening app" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob], "private_#{[alice.id, bob.id].sort.join('_')}")
    sign_in alice

    get rooms_path
    assert_response :success
    assert_select "#direct-rooms a[href=?]", room_path(room), text: /#{Regexp.escape(bob.chat_label)}/
    assert_not_includes response.body, bob.email, "Directory must not expose another user\'s login email"
    assert_select "#empty-conversation", count: 1

    get room_path(room)
    assert_response :success
    assert_select "#single_room h4", text: bob.chat_label
    assert_select "#direct-rooms a[href=?]", room_path(room), count: 1
  end

  test "unrelated account cannot discover or open another pair's private room" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob], "private_#{[alice.id, bob.id].sort.join('_')}")
    stranger = User.create!(email: "outsider-direct@example.test", password: "secure-password-123")
    sign_in stranger

    get rooms_path
    assert_response :success
    assert_select "#direct-rooms a[href=?]", room_path(room), count: 0

    get room_path(room)
    assert_response :forbidden
  end

  test "room navigation does not pretend a session is online without heartbeat evidence" do
    alice = users(:one)
    alice.update!(status: :offline)
    sign_in alice

    # People are only rendered after an explicit display-label search.
    get rooms_path, params: { people: users(:two).chat_label }
    assert_response :success
    assert_equal "offline", alice.reload.status
    assert_select "[aria-label='Presence unavailable']", minimum: 1
    assert_select ".status-circle.bg-success", count: 0

    get room_path(rooms(:one)), params: { people: users(:two).chat_label }
    assert_response :success
    assert_equal "offline", alice.reload.status
    assert_select ".status-circle.bg-success", count: 0
  end

  test "guest cannot view rooms" do
    get rooms_path
    assert_redirected_to new_user_session_path
  end

  test "room HTML provides only the authorized channel subscription" do
    sign_in users(:one)
    get room_path(rooms(:one))

    assert_response :success
    assert_select 'turbo-cable-stream-source[channel="RoomMessagesChannel"]', count: 1
    assert_select 'turbo-cable-stream-source[channel="Turbo::StreamsChannel"]', count: 0
    assert_select 'turbo-cable-stream-source[data-room-id]', count: 1
  end

  test "nonparticipant cannot view private room" do
    sign_in users(:one)
    private_room = Room.create!(name: "private-test", is_private: true)
    private_room.participants.create!(user: users(:two))

    get room_path(private_room)
    assert_response :forbidden
  end

  test "nonmember cannot write to public room" do
    sign_in users(:one)
    assert_no_difference "Message.count" do
      post room_messages_path(rooms(:two)), params: { message: { body: "Unauthorized" } }
    end
    assert_response :forbidden
  end

  test "anonymous cannot write to room" do
    post room_messages_path(rooms(:one)), params: { message: { body: "Unauthorized" } }
    assert_redirected_to new_user_session_path
  end

  test "leave revokes HTTP room access and message writes until rejoin" do
    room = rooms(:one)
    sign_in users(:one)

    get room_path(room)
    assert_response :success

    delete leave_room_path(room)
    assert_redirected_to rooms_path

    get room_path(room)
    assert_response :forbidden

    assert_no_difference "Message.count" do
      post room_messages_path(room), params: { message: { body: "revoked user" } }
    end
    assert_response :forbidden

    post join_room_path(room)
    assert_redirected_to room_path(room)

    get room_path(room)
    assert_response :success
  end

  test "join and leave are state changing verbs" do
    sign_in users(:one)
    assert_raises(ActionController::RoutingError) do
      Rails.application.routes.recognize_path(join_room_path(rooms(:one)), method: :get)
    end

    sign_in users(:one)
    post join_room_path(rooms(:one))
    assert_redirected_to room_path(rooms(:one))
    assert rooms(:one).joinables.exists?(user: users(:one))

    delete leave_room_path(rooms(:one))
    assert_redirected_to rooms_path
    assert_not rooms(:one).joinables.exists?(user: users(:one))
  end

  test "admin create normalizes public room name and assigns creator membership" do
    admin = users(:one)
    admin.update!(role: :admin)
    sign_in admin

    assert_difference({ "Room.count" => 1, "Joinable.count" => 1 }) do
      post rooms_path, params: { room: { name: "  Team   Updates  " } }
    end

    room = Room.find_by!(name: "Team Updates")
    assert_redirected_to room_path(room)
    assert room.accessible_to?(admin)
  end

  test "admin create reports invalid public names without a server exception or losing the form" do
    admin = users(:one)
    admin.update!(role: :admin)
    sign_in admin

    [
      ["  ", /can't be blank/i],
      ["A", /too short/i],
      ["x" * 61, /too long/i],
      ["general", /already been taken/i]
    ].each do |name, message|
      assert_no_difference({ "Room.count" => 0, "Joinable.count" => 0 }) do
        post rooms_path, params: { room: { name: name } }
      end
      assert_response :unprocessable_entity
      assert_select "body.chat-workspace", count: 1
      assert_select "#new-room-errors[role=alert]", text: message
      assert_select "form[action=?][method=post]", rooms_path, count: 1
      assert_select 'input[name="room[name]"][maxlength="60"]', count: 1
    end
  end

end
