require "application_system_test_case"

class AccountWritingDefaultsSystemTest < ApplicationSystemTestCase
  def login(user)
    # Full-suite Chrome may reuse a session left authenticated by another
    # system scenario. Isolate this account's login before visiting Devise.
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    assert_field "Email"
    fill_in "Email", with: user.email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
  end

  def choose(selector, text)
    find("#{selector} + .sd-ui-select .sd-ui-select__trigger").click
    find("#{selector} + .sd-ui-select .sd-ui-select__option", text: text, visible: true).click
  end

  test "account defaults persist in a new room and explicit room overrides can be reset" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    login(alice)
    visit edit_user_registration_path

    assert_selector "#account-writing-defaults .sd-account-ai-grid", visible: true
    choose "#account-ai-profile", "Business"
    assert_equal "professional_client_reply", find("#account-ai-style", visible: :all).value
    assert_equal "professional", find("#account-ai-tone", visible: :all).value
    choose "#account-ai-language", "Russian"
    assert_equal "ru", find("#account-ai-language", visible: :all).value
    click_button "Save defaults"
    assert_selector "#account-writing-defaults", text: "Account defaults saved", wait: 10
    assert AiAccountWritingPreference.exists?(user: alice, language: "ru",
      writing_style: "professional_client_reply")

    visit room_path(room, ui_locale: :en)
    fill_in "chat-text", with: "A synthetic unsent client request."
    open_message_settings_from_launcher
    expand_writing_profiles
    assert_selector ".sd-ai-room-preference-origin", text: "Inherited from account", visible: :all
    assert_equal "ru", find("select[data-ai-draft-target='languageSelect']", visible: :all).value
    assert_equal "professional", find("select[data-ai-draft-target='toneSelect']", visible: :all).value
    assert_selector "button[data-profile-id='business'][aria-pressed='true']"
    assert find("[data-ai-draft-target='resetRoomDefaults']").disabled?

    expand_ai_style(:draft)
    within "#ai-draft-panel .sd-ai-draft-presets" do
      click_button "Friendly"
    end
    assert_selector ".sd-ai-room-preference-origin", text: "Room override", visible: :all, wait: 10
    assert_equal "friendly", AiRoomWritingPreference.find_by!(room: room, user: alice).writing_style
    find("[data-ai-draft-target='resetRoomDefaults']").click
    assert_selector ".sd-ai-room-preference-origin", text: "Inherited from account", visible: :all, wait: 10
    assert_not AiRoomWritingPreference.exists?(room: room, user: alice)
    assert_field "chat-text", with: "A synthetic unsent client request."
    assert_selector "#ai-draft-panel:not([hidden])"
    assert_equal "ru", find("select[data-ai-draft-target='languageSelect']", visible: :all).value
    assert_equal "professional_client_reply",
      AiWorkspace::WritingPreferenceResolver.for(user: alice, room: room).effective.fetch(:writing_style)
    assert_equal 0, room.messages.reload.count
  end

  test "a second account does not inherit someone else's defaults" do
    alice, bob = users(:one), users(:two)
    AiAccountWritingPreference.create!(user: alice,
      profile_id: "business", writing_style: "professional_client_reply",
      language: "ru", tone: "professional")
    login bob
    visit edit_user_registration_path
    assert_equal "auto", find("#account-ai-language", visible: :all).value
    assert_equal "polish_clarity", find("#account-ai-style", visible: :all).value
    assert_selector "#account-writing-defaults", text: "Using system defaults"
    assert_equal 1, AiAccountWritingPreference.count
  end

  test "private group member sees shared defaults, personal override and latest shared reset" do
    owner, member = users(:one), users(:two)
    room = Room.create!(name: "Shared defaults browser acceptance", kind: "private_group",
      is_private: true, owner: owner)
    room.participants.create!(user: owner, group_role: "owner")
    room.participants.create!(user: member, group_role: "member")
    shared = { profile_id: "universal", writing_style: "polish_clarity",
      language: "en", tone: "neutral" }
    AiWorkspace::SharedWritingPreferences.write(room: room, actor: owner,
      attributes: shared, expected_revision: 0)

    login(member)
    visit room_path(room, ui_locale: :en)
    fill_in "chat-text", with: "Keep this unsent note intact."
    open_message_settings_from_launcher
    expand_writing_profiles
    assert_selector ".sd-ai-room-preference-origin",
      text: "Inherited from room defaults", visible: :all
    assert_equal "shared", find("[data-ai-draft-preference-source]",
      visible: :all)["data-ai-draft-preference-source"]
    assert_equal "en", find("select[data-ai-draft-target='languageSelect']", visible: :all).value
    assert find("[data-ai-draft-target='resetRoomDefaults']").disabled?

    expand_ai_style(:draft)
    within "#ai-draft-panel .sd-ai-draft-presets" do
      click_button "Friendly"
    end
    assert_selector ".sd-ai-room-preference-origin", text: "Room override", visible: :all, wait: 10
    assert_equal "friendly", AiRoomWritingPreference.find_by!(user: member, room: room).writing_style

    AiWorkspace::SharedWritingPreferences.write(room: room, actor: owner,
      attributes: shared.merge(language: "hy"), expected_revision: 1)
    find("[data-ai-draft-target='resetRoomDefaults']").click
    assert_selector ".sd-ai-room-preference-origin",
      text: "Inherited from room defaults", visible: :all, wait: 10
    assert_equal "hy", find("select[data-ai-draft-target='languageSelect']", visible: :all).value
    assert_nil AiRoomWritingPreference.find_by(room: room, user: member)
    assert_field "chat-text", with: "Keep this unsent note intact."
    assert_equal 0, room.messages.count
    assert_equal 0, AiUsageReservation.count
  end
  test "personal AI settings persist independently and recover from stale revision" do
    alice, bob = users(:one), users(:two)
    login alice
    visit edit_user_registration_path(ui_locale: :en)
    within "#account-personal-ai" do
      assert_text "AI ON"
      assert_selector "[role=switch][aria-checked=true]"
      find("[role=switch][aria-checked=true]").click
      assert_text "AI OFF"
      assert_selector "[role=switch][aria-checked=false]"
      assert_text "Saved"
    end
    assert_equal false, AiPersonalEnablement.find_by!(user: alice).enabled
    assert_nil AiPersonalEnablement.find_by(user: bob)

    visit edit_user_registration_path(ui_locale: :en)
    within "#account-personal-ai" do
      assert_text "AI OFF"
      assert_selector "[role=switch][aria-checked=false]"
      assert_selector "[role=switch][aria-checked=false]:not([disabled])"
    end
    AiWorkspace::PersonalEnablement.write(actor: alice, enabled: true, expected_revision: 1)
    AiWorkspace::PersonalEnablement.write(actor: alice, enabled: false, expected_revision: 2)
    within "#account-personal-ai" do
      find("[role=switch][aria-checked=false]").click
      assert_text "Setting changed in another session. Latest value loaded."
      assert_text "AI OFF"
      assert_selector "[role=switch][aria-checked=false]"
      find("[role=switch][aria-checked=false]").click
      assert_text "AI ON"
      assert_selector "[role=switch][aria-checked=true]"
    end
    assert_equal 4, AiPersonalEnablement.find_by!(user: alice).revision
    login bob
    visit edit_user_registration_path(ui_locale: :en)
    within "#account-personal-ai" do
      assert_text "AI ON"
      assert_selector "[role=switch][aria-checked=true]"
      find("[role=switch][aria-checked=true]").click
      assert_text "AI OFF"
      assert_selector "[role=switch][aria-checked=false]"
    end
    assert AiPersonalEnablement.find_by!(user: alice).enabled
    refute AiPersonalEnablement.find_by!(user: bob).enabled
    assert_equal 0, AiUsageReservation.count
  end
  test "private peer indicators update without reloading or changing an unsent draft" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    AiWorkspace::PersonalEnablement.write(actor: bob, enabled: false, expected_revision: 0)
    login alice
    visit room_path(room, ui_locale: :en)
    indicator = "[data-ai-member-user-id='#{bob.id}']"
    assert_selector "#{indicator}[data-ai-member-state='off']", text: "AI OFF", wait: 15
    fill_in "chat-text", with: "Preserve my unsent message."
    AiWorkspace::PersonalEnablement.write(actor: bob, enabled: true, expected_revision: 1)
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    assert_selector "#{indicator}[data-ai-member-state='on']", text: "AI ON", wait: 15
    assert_field "chat-text", with: "Preserve my unsent message."
    assert_nil AiPersonalEnablement.find_by(user: alice)
    assert_equal 0, room.messages.count
    assert_equal 0, AiUsageReservation.count
  end

  test "private group roster shows independent AI preferences and clears removed member status" do
    owner, member = users(:one), users(:two)
    room = Room.create!(name: "AI indicator browser group", kind: "private_group",
      is_private: true, owner: owner)
    room.participants.create!(user: owner, group_role: "owner")
    room.participants.create!(user: member, group_role: "member")
    AiWorkspace::PersonalEnablement.write(actor: member, enabled: false, expected_revision: 0)
    login owner
    visit room_path(room, ui_locale: :en)
    find("#private-group-details > summary").click
    assert_selector "[data-ai-member-user-id='#{owner.id}'][data-ai-member-state='on']", text: "AI ON", wait: 15
    assert_selector "[data-ai-member-user-id='#{member.id}'][data-ai-member-state='off']", text: "AI OFF", wait: 15
    original_size = page.current_window.size
    begin
      [320, 400].each do |width|
        page.current_window.resize_to(width, 793)
        assert_selector "#private-group-details[open] .sd-private-group-members > li", count: 2
        geometry = page.evaluate_script(<<~JS)
          (() => {
            const list = document.querySelector("#private-group-details .sd-private-group-members")
            const rows = [...list.querySelectorAll(":scope > li")]
            const rect = el => el.getBoundingClientRect()
            const aligned = selector => {
              const a = rows.map(row => rect(row.querySelector(selector)))
              return a.every(r => Math.abs(r.left-a[0].left)<2 && Math.abs(r.width-a[0].width)<2)
            }
            const colors = [...list.querySelectorAll(".sd-room-ai-member-indicator")].map(el => {
              const probe = document.createElement("span")
              probe.style.color = el.dataset.aiMemberState==="on" ? "var(--sd-success)" : "var(--sd-danger)"
              el.parentElement.append(probe)
              const expected = getComputedStyle(probe).color
              probe.remove()
              return getComputedStyle(el).color===expected
            })
            const remove = list.querySelector(".sd-private-group-remove")
            const danger = document.createElement("span")
            danger.style.color = "var(--sd-danger)"
            remove.parentElement.append(danger)
            const dangerColor = getComputedStyle(danger).color
            danger.remove()
            const glyph = remove.querySelector("svg.sd-icon")
            return {iconOnly: Boolean(glyph && !remove.textContent.trim() &&
                remove.getAttribute("aria-label") && getComputedStyle(glyph).color===dangerColor),
              aligned:aligned(".sd-private-group-member-avatar") &&
                aligned(".sd-private-group-member-name") && aligned(".sd-room-ai-member-indicator"),
              semantic:colors.length===2 && colors.every(Boolean),
              touch:rect(remove).height>=43.5 && rect(remove).width>=43.5,
              contained:list.scrollWidth<=list.clientWidth+1 &&
                document.documentElement.scrollWidth<=innerWidth+1}
          })()
        JS
        %w[iconOnly aligned semantic touch contained].each do |key|
          assert geometry.fetch(key), "#{width}px roster #{key}: #{geometry.inspect}"
        end
      end
    ensure
      page.current_window.resize_to(*original_size)
    end
    room.participants.where(user: member).delete_all
    page.execute_script("document.dispatchEvent(new Event('room-membership:changed'))")
    assert_no_selector "[data-ai-member-user-id='#{member.id}'][data-ai-member-state='off']", visible: :all, wait: 15
    assert_no_selector "[data-ai-member-user-id='#{member.id}'][data-ai-member-state='on']", visible: :all
    assert_equal 0, AiUsageReservation.count
  end
  test "owner saves shared defaults while member has read only access and retains personal override" do
    owner, member = users(:one), users(:two)
    room = Room.create!(name: "Owner defaults browser acceptance", kind: "private_group",
      is_private: true, owner: owner)
    room.participants.create!(user: owner, group_role: "owner")
    room.participants.create!(user: member, group_role: "member")
    personal = AiRoomWritingPreference.create!(room: room, user: member,
      profile_id: "universal", writing_style: "polish_clarity", language: "es", tone: "neutral")
    AiWorkspace::PersonalEnablement.write(actor: member, enabled: false, expected_revision: 0)
    login owner
    visit room_path(room, ui_locale: :en)
    fill_in "chat-text", with: "Keep owner draft."
    open_message_settings_from_launcher
    click_button "Room settings"
    within "#shared-writing-defaults" do
      assert_button "Save room defaults", disabled: false, wait: 10
      original_size = page.current_window.size
      begin
        [320, 400, 600].each do |width|
          page.current_window.resize_to(width, 793)
          geometry = page.evaluate_script(<<~JS)
            (() => {
              const root = document.querySelector("#shared-writing-defaults")
              const rail = root.querySelector(".sd-shared-defaults-grid")
              const fields = [...rail.querySelectorAll(".sd-shared-defaults-field")]
              const rect = el => el.getBoundingClientRect()
              const boxes = fields.map(rect), bounds = rect(rail)
              const triggers = fields.map(f => f.querySelector(".sd-ui-select__trigger"))
              const actionRail = root.querySelector(".sd-shared-defaults-actions")
              const actionButtons = [...actionRail.querySelectorAll(":scope > button:not([hidden])")]
              const buttons = actionButtons.map(rect)
              const footer = rect(actionRail)
              const describe = el => {
                const r = rect(el), c = getComputedStyle(el)
                return {left:r.left,right:r.right,top:r.top,width:r.width,height:r.height,
                  display:c.display,boxSizing:c.boxSizing,borderLeft:c.borderLeftWidth,
                  borderRight:c.borderRightWidth,marginLeft:c.marginLeft,marginRight:c.marginRight}
              }
              const sameRow = xs => xs.every(x => Math.abs(x.top-xs[0].top)<2 && Math.abs(x.width-xs[0].width)<2)
              const reachable = triggers.every(el => {
                el.scrollIntoView({block:"nearest",inline:"nearest"})
                const r = rect(el)
                return r.left>=bounds.left-2 && r.right<=bounds.right+2 && r.height>=43.5
              })
              rail.scrollLeft=0
              return {fields:boxes.length===4 && sameRow(boxes),
                selectors:sameRow(triggers.map(rect)), reachable,
                footer:buttons.length===2 && sameRow(buttons) &&
                  buttons.every(r=>r.height>=43.5 && r.width>=43.5 && Math.abs(r.height-buttons[0].height)<2) &&
                  Math.abs(buttons[0].left-footer.left)<2 && Math.abs(buttons.at(-1).right-footer.right)<2,
                contained:["auto","scroll"].includes(getComputedStyle(rail).overflowX) &&
                  document.documentElement.scrollWidth<=innerWidth+1,
                details:{footer:describe(actionRail),buttons:actionButtons.map(describe),
                  columns:getComputedStyle(actionRail).gridTemplateColumns}}
            })()
          JS
          %w[fields selectors reachable footer contained].each do |key|
            assert geometry.fetch(key), "#{width}px shared defaults #{key}: #{geometry.inspect}"
          end
        end
      ensure
        page.current_window.resize_to(*original_size)
      end
      choose "#shared-default-profile", "Business"
      assert_equal "professional_client_reply", find("#shared-default-style", visible: :all).value
      assert_equal "professional", find("#shared-default-tone", visible: :all).value
      assert_selector "#shared-default-style + .sd-ui-select .sd-ui-select__value", text: "Professional Client Reply"
      choose "#shared-default-profile", "Universal"
      choose "#shared-default-language", "Russian"
      click_button "Save room defaults"
      assert_selector "[role='status']", exact_text: "Saved", wait: 10
    end
    record = AiRoomSharedWritingPreference.find_by!(room: room)
    assert_equal "ru", record.language
    assert_equal 1, record.revision
    assert_selector "[data-ai-draft-preference-source=\'shared\']", visible: :all, wait: 10
    assert_selector "select[data-ai-draft-target=\'languageSelect\'] option[value=\'ru\']:checked", visible: :all, wait: 10
    AiWorkspace::SharedWritingPreferences.write(room: room, actor: owner,
      attributes: record.public_snapshot.merge(language: "hy"), expected_revision: 1)
    within "#shared-writing-defaults" do
      choose "#shared-default-language", "English"
      click_button "Save room defaults"
      assert_text "Changed in another session. Latest defaults loaded; review before saving again.", wait: 10
      assert_equal "hy", find("#shared-default-language", visible: :all).value
      choose "#shared-default-language", "Russian"
      click_button "Save room defaults"
      assert_selector "[role='status']", exact_text: "Saved", wait: 10
    end
    assert_equal 3, record.reload.revision
    assert_field "chat-text", with: "Keep owner draft."
    login member
    visit room_path(room, ui_locale: :en)
    fill_in "chat-text", with: "Keep member draft."
    open_message_settings_from_launcher
    click_button "Room settings"
    within "#shared-writing-defaults" do
      assert_selector "#shared-default-language + .sd-ui-select .sd-ui-select__trigger:disabled", wait: 10
      assert_selector "#shared-default-language:disabled", visible: :all
      assert_equal "ru", find("#shared-default-language", visible: :all).value
      assert_no_button "Save room defaults"
      original_size = page.current_window.size
      begin
        page.current_window.resize_to(320, 793)
        assert_equal true, page.evaluate_script(<<~JS)
          (() => {
            const rail = document.querySelector("#shared-writing-defaults .sd-shared-defaults-actions")
            const save = rail.querySelector(".sd-shared-defaults-save")
            const refresh = rail.querySelector("[data-action='shared-writing-defaults#refresh']")
            const a = rail.getBoundingClientRect(), b = refresh.getBoundingClientRect()
            return save.hidden && save.getClientRects().length===0 &&
              b.height>=43.5 && b.width>=43.5 &&
              Math.abs(a.left-b.left)<2 && Math.abs(a.right-b.right)<2
          })()
        JS
      ensure
        page.current_window.resize_to(*original_size)
      end
    end
    assert_equal "es", personal.reload.language
    assert_equal "es", AiWorkspace::WritingPreferenceResolver.for(user: member, room: room).effective.fetch(:language)
    assert_field "chat-text", with: "Keep member draft."
    refute AiPersonalEnablement.find_by!(user: member).enabled
    assert_equal 0, room.messages.count
    assert_equal 0, AiUsageReservation.count
    assert_equal 0, AiRoomContextConsent.where(room: room).count
  end
  test "personal AI OFF disables generation but permits ordinary manual Send" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    AiWorkspace::PersonalEnablement.write(actor: alice, enabled: false, expected_revision: 0)
    login alice
    visit room_path(room, ui_locale: :en)
    assert_selector "[data-personal-ai-enabled='false']"
    assert_selector "[data-personal-ai-off-notice]", text: "AI OFF"
    fill_in "chat-text", with: "Manual message while AI is disabled."
    assert_selector "[data-quick-beautify-target='generate']:not([disabled])", visible: :all
    assert_selector "[data-ai-answer-entry-target='trigger']:not([disabled])", visible: :all
    assert_no_selector "[data-ai-draft-generate-url], [data-quick-beautify-url], [data-ai-answer-entry-generate-url-value]", visible: :all
    find("button.composer-send").click
    assert_selector "#messages-container", text: "Manual message while AI is disabled.", wait: 15
    message = room.messages.find_by!(body: "Manual message while AI is disabled.")
    assert_equal alice.id, message.user_id
    refute message.ai_assisted?
    assert_equal 0, AiUsageReservation.count
    assert_nil AiPersonalEnablement.find_by(user: bob)
    login bob
    visit room_path(room, ui_locale: :en)
    assert_selector "[data-personal-ai-enabled='true']"
    assert_selector "[data-personal-ai-off-notice][data-state=on]", text: "AI ON"
    assert_selector "[data-ai-member-user-id='#{alice.id}'][data-ai-member-state='off']", wait: 15
  end
  test "open composer refreshes personal OFF and ON without losing draft or enabling spend" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    login alice
    visit room_path(room, ui_locale: :en)
    assert_selector "[data-personal-ai-enabled='true']"
    fill_in "chat-text", with: "Preserve this cross-tab draft."
    AiWorkspace::PersonalEnablement.write(actor: alice, enabled: false, expected_revision: 0)
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    assert_selector "[data-personal-ai-enabled='false']", wait: 15
    assert_selector "[data-personal-ai-off-notice]", text: "AI OFF"
    assert_selector "[data-quick-beautify-target='generate']:not([disabled])", visible: :all
    assert_selector "[data-ai-answer-entry-target='trigger']:not([disabled])", visible: :all
    assert_field "chat-text", with: "Preserve this cross-tab draft."
    AiWorkspace::PersonalEnablement.write(actor: alice, enabled: true, expected_revision: 1)
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    assert_selector "[data-personal-ai-enabled='true']", wait: 15
    assert_selector "[data-personal-ai-off-notice][data-state=on]", text: "AI ON"
    assert_field "chat-text", with: "Preserve this cross-tab draft."
    assert_equal 0, room.messages.count
    assert_equal 0, AiUsageReservation.count
  end

  test "composer rendered OFF requires explicit refresh after ON and keeps unsent text" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    AiWorkspace::PersonalEnablement.write(actor: alice, enabled: false, expected_revision: 0)
    login alice
    visit room_path(room, ui_locale: :en)
    assert_selector "[data-personal-ai-enabled='false']"
    fill_in "chat-text", with: "Do not reload this draft."
    AiWorkspace::PersonalEnablement.write(actor: alice, enabled: true, expected_revision: 1)
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    assert_selector "[data-personal-ai-enabled='reload']", wait: 15
    assert_selector "[data-personal-ai-off-notice]", text: "AI ON"
    assert_selector "[data-personal-ai-readiness-target='reloadHint']", text: "Refresh"
    assert_selector "[data-quick-beautify-target='generate']:not([disabled])", visible: :all
    assert_selector "[data-ai-answer-entry-target='trigger']:not([disabled])", visible: :all
    assert_no_selector "[data-ai-draft-generate-url], [data-quick-beautify-url], [data-ai-answer-entry-generate-url-value]", visible: :all
    assert_field "chat-text", with: "Do not reload this draft."
    assert_equal 0, room.messages.count
    assert_equal 0, AiUsageReservation.count
  end

  test "account readiness fetch failure disables generation without changing manual draft" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    login alice
    visit room_path(room, ui_locale: :en)
    assert_selector "[data-personal-ai-enabled='true']"
    fill_in "chat-text", with: "Keep draft during readiness outage."
    # Simulate only the account readiness transport failure in this browser.
    # No production endpoint is called or changed.
    page.execute_script(<<~JS, account_ai_enablement_path)
      const path = arguments[0]
      const original = window.fetch.bind(window)
      window.fetch = (input, options) => {
        const url = typeof input === "string" ? input : input.url
        if (new URL(url, window.location.href).pathname === path)
          return Promise.reject(new Error("Synthetic readiness outage"))
        return original(input, options)
      }
      window.dispatchEvent(new Event("focus"))
    JS
    assert_selector "[data-personal-ai-enabled='unknown']", wait: 15
    assert_selector "[data-personal-ai-off-notice]", text: "Unknown"
    assert_selector "[data-quick-beautify-target='generate']:not([disabled])", visible: :all
    assert_selector "[data-ai-answer-entry-target='trigger']:not([disabled])", visible: :all
    assert_field "chat-text", with: "Keep draft during readiness outage."
    assert_equal 0, room.messages.count
    assert_equal 0, AiUsageReservation.count
  end
end
