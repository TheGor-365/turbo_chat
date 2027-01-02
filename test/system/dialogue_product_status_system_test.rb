# frozen_string_literal: true

require "application_system_test_case"
require "warden/test/helpers"
require "minitest/mock"

class DialogueProductStatusSystemTest < ApplicationSystemTestCase
  include Warden::Test::Helpers

  setup do
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer],
      "private_#{[@owner.id, @peer.id].sort.join('_')}")
    @key = AiWorkspace::DialogueOfflineConfiguration::ENV_KEY
    @prior = ENV.delete(@key)
    [@owner, @peer].each do |user|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
    end
    Warden.test_mode!
    login_as @owner, scope: :user
  end

  teardown do
    ENV[@key] = @prior
    Warden.test_reset!
  end

  test "pilot owner reloads without preview or peer request" do
    with_pilot_panel(:owner) do
      assert_selector "[data-dialogue-product-status-target='configure']:enabled"
      assert_no_selector "[data-dialogue-product-status-target='stop']"
      assert_equal ["GET setup"], page.evaluate_script("window.pilotReads")
    end
  end

  test "pilot customer reviews and declines confirmation without owner data or draft loss" do
    with_pilot_panel(:customer) do
      button = "[data-dialogue-product-status-target='agree']"
      assert_selector "#{button}:enabled"
      assert_text I18n.t("ui.dialogue_automation.product.pilot_notice", locale: :en)
      assert_no_selector "[data-dialogue-product-status-target='configure']"
      find(button).click
      find("#sd-confirm-dialog[open] [data-confirm-cancel]").click
      assert_no_selector "#sd-confirm-dialog[open]", visible: :all
      assert_equal ["GET peer"], page.evaluate_script("window.pilotReads")

      # An immediate reopen must discard the previous confirmation even
      # when the browser coalesces both transitions into one toggle event.
      find(button).click
      assert_selector "#sd-confirm-dialog[open]"
      page.execute_script <<~JS
        const fold = document.querySelector("#sd-room-dialogue-automation")
        fold.open = false
        fold.open = true
      JS
      assert_no_selector "#sd-confirm-dialog[open]", visible: :all
      assert_selector "#{button}:enabled"
      assert_equal ["GET peer", "GET peer"], page.evaluate_script("window.pilotReads")
    end
  end

  # Synthetic room only. Never capture a real account, login form or live API.
  test "Russian pilot owner can inspect the saved FAQ limits without writing" do
    with_pilot_panel(:owner, locale: :ru) do
      pilot_frame("owner", "configure")
      find("[data-dialogue-product-status-target='configure']:enabled").click
      assert_selector "[data-dialogue-product-status-target='budget']", visible: true
      assert_equal "300", find("[data-dialogue-product-status-target='duration']").value
      guide = I18n.t("ui.dialogue_automation.product.pilot_faq_guide", locale: :ru)
      help = ".sd-dialogue-owner-editor__active > .sd-dialogue-help"
      assert_no_selector "#{help}[open]"
      find("#{help} summary").send_keys(:space)
      assert_text guide
      find("#{help} summary").send_keys(:space)
      assert_no_text guide
      pilot_frame("limits", "budget")
      pilot_frame("schedule", "review")
      page.current_window.resize_to(390, 844)
      pilot_frame("mobile-limits", "budget")
      pilot_frame("progress-ru", "progress")
      pilot_frame("mobile-schedule", "review")
      find("[data-option='operator']").click
      assert_selector "#sd-option-operator:not([inert]) li", text: "Платёж или возврат"
      pilot_frame("handoff-settings-ru", "choices")
      find("[data-dialogue-product-status-target='turns']").set("2")
      assert_selector "[data-limit-error]", text: "при этом бюджете — 1"
      assert_selector "[data-meter='settings'][data-state='blocked']"
      find("[data-dialogue-product-status-target='review']").click
      assert_selector "[data-dialogue-product-status-target='status']", text: "при этом бюджете — 1"
      find("[data-dialogue-product-status-target='turns']").set("1")
      assert_no_selector "[data-limit-error]"
      assert_equal ["GET setup"], page.evaluate_script("window.pilotReads")
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "Russian pilot customer sees the notice and can cancel on a narrow screen" do
    page.current_window.resize_to(390, 844)
    with_pilot_panel(:customer, locale: :ru) do
      assert_text I18n.t("ui.dialogue_automation.product.pilot_notice", locale: :ru)
      assert_no_selector "[data-dialogue-product-status-target='configure']"
      assert_no_text I18n.t("ui.dialogue_automation.product.pilot_faq_guide", locale: :ru)
      compact = find(".sd-conversation-meta .sd-peer-ai-compact")
      assert_operator page.evaluate_script("arguments[0].getBoundingClientRect().height", compact), :<=, 20
      pilot_frame("terms", "peerFacts")
      handoff = ".sd-dialogue-handoff summary"
      payment = I18n.t("ui.dialogue_automation.peer.escalation_payment_or_refund", locale: :ru)
      assert_no_text payment
      find(handoff).click
      assert_text payment
      find(handoff).click
      assert_no_text payment
      pilot_frame("notice", "agree")
      find("[data-dialogue-product-status-target='agree']:enabled").click
      cancel = find("#sd-confirm-dialog[open] [data-confirm-cancel]")
      within "#sd-confirm-message" do
        assert_text "0.1 USD"
        assert_text "300"
        assert_text "#{I18n.t("ui.dialogue_automation.owner.turns", locale: :ru)}: 1"
      end
      pilot_frame("confirmation", nil)
      cancel.click
      assert_no_selector "#sd-confirm-dialog[open]", visible: :all
      assert_equal ["GET peer"], page.evaluate_script("window.pilotReads")
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  def pilot_frame(name, target)
    return unless ENV["PILOT_REVIEW_FRAMES"] == "1" && Rails.env.test?

    if target
      node = find("[data-dialogue-product-status-target='#{target}']")
      page.execute_script("arguments[0].scrollIntoView({block:'center',behavior:'instant'})", node)
    end
    page.evaluate_async_script("const done = arguments[0]; requestAnimationFrame(() => requestAnimationFrame(() => done(true)))")
    directory = Rails.root.join("tmp", "pilot-review")
    FileUtils.mkdir_p(directory)
    page.driver.browser.save_screenshot(directory.join("#{name}.png").to_s)
  end

  def with_pilot_panel(role, locale: :en)
    previous = ENV[PilotCohortAccess::ENV_KEY]
    ids = role == :owner ? [@owner.id, @peer.id] : [@peer.id, @owner.id]
    ENV[PilotCohortAccess::ENV_KEY] = [@room.id, *ids].join(":")
    DemoAccessPolicy.stub(:pilot_setup_available?, true) do
      visit room_path(@room, ui_locale: locale)
      assert_selector "[data-dialogue-product-status-role-value='#{role}']", visible: :all
      draft = "Is your workshop open on Friday after 17:00?"
      fill_in "chat-text", with: draft
      page.execute_script <<~JS
        const original = window.fetch.bind(window)
        window.pilotReads = []
        const locked = {runtime_status:"unavailable",activation_available:false,paid_authorized:false,send_authorized:false}
        const terms = {...locked,status:"configured",revision:1,configured_mode:"auto_limited",
          channel:"chat",max_spend_ticks:1000000000,max_turns:1,max_duration_seconds:300,
          schedule:{timezone:"Etc/UTC",windows:[[5,600,1080]]},
          mandatory_escalations:#{AiWorkspace::DialogueConfiguration::REQUIRED_ESCALATIONS.to_json},
          peer_decision:"pending",expected_event_id:null,grant_available:true,withdraw_available:false}
        window.fetch = (url, opts = {}) => {
          if (!String(url).includes("/ai/dialogue-setup")) return original(url,opts)
          const path = new URL(url,location.href).pathname.split("/").pop()
          window.pilotReads.push((opts.method || "GET")+" "+(path === "dialogue-setup" ? "setup" : path))
          const owner = {setup:{...terms,...#{(locale == :ru ? {preset: "clarify_and_handoff_v1", locale: "ru"} : {}).to_json},goal_source:"room_instructions",goal_revision:1},
            goal_prerequisite:{status:"configured",revision:1,source:"room_instructions"},
            readiness:{...locked,revision:1,blocker:"runtime_unavailable"}}
          return Promise.resolve(new Response(JSON.stringify(path === "peer" ? terms : owner),
            {headers:{"Content-Type":"application/json"}}))
        }
      JS
      find(".sd-g1-workspace-launch").click
      find("#sd-mobile-workspace [data-workspace-tab='room']").click
      find("#sd-room-dialogue-automation > summary").click
      yield
      assert_equal draft, find("#chat-text", visible: :all).value
    end
  ensure
    ENV[PilotCohortAccess::ENV_KEY] = previous
  end

  test "pilot signed FAQ crosses real owner and customer HTTP sessions and permits withdrawal after shutdown" do
    cohort_key = PilotCohortAccess::ENV_KEY
    scope_key = AiWorkspace::DialoguePilotScope::ENV_KEY
    previous = [cohort_key, scope_key].to_h { |key| [key, ENV[key]] }
    ENV[cohort_key] = [@room.id, @owner.id, @peer.id].join(":")
    ENV[scope_key] = "#{ENV[cohort_key]}:#{'b' * 32}"
    goal = "Answer questions about workshop opening hours only. Hand off quotes and booking requests."
    question = "Friday hours?"
    answer = "The workshop opens on Fridays from 10:00 to 18:00 UTC."
    root = "#sd-dialogue-product-status"
    peer = "#sd-dialogue-product-peer-terms"
    confirm = "#sd-confirm-dialog[open] [data-confirm-accept]"
    open_settings = lambda do
      find(".sd-g1-workspace-launch").click
      find("#sd-mobile-workspace [data-workspace-tab='room']").click
      find("#sd-room-dialogue-automation > summary").click
    end

    # Only the release gate and environment are simulated. No fetch interception,
    # no provider credentials, no activation or worker. Use the actual Rails store.
    DemoAccessPolicy.stub(:pilot_setup_available?, true) do
      page.current_window.resize_to(390, 844)
      visit room_path(@room, ui_locale: :en)
      assert_selector "#{root}[data-dialogue-product-status-role-value='owner']", visible: :all
      faq_id = nil
      assert_no_difference ["AiUsageReservation.count", "AiDialogueIntakeActivationEvent.count",
        "AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count", "Message.count"] do
        open_settings.call
        find(".sd-business-goal:not([inert]) summary").click
        find("#sd-business-description").set("Repair workshop")
        find("[data-task='hours']").click
        find("[data-compose-goal]").click
        editor = find("[data-room-ai-instructions-target='editor']")
        assert_includes editor.value, "Repair workshop"
        editor.set(goal)
        click_button "Save version"
        assert_selector ".sd-room-ai-instructions__status", text: "Version saved for room members", wait: 10

        visit room_path(@room, ui_locale: :en)
        open_settings.call
        product_action("configure", "Configure or edit automation")
        find("[data-option='faq_link']").click
        find("#sd-option-faq_link [data-check='faq']").click
        within("dialog[open] #sd-ai-knowledge-panel") do
          find("[data-ai-knowledge-manager-target='faq']:enabled").click
          find("[data-ai-knowledge-manager-target='question']").set(question)
          find("[data-ai-knowledge-manager-target='text']").set(answer)
          find("[data-ai-knowledge-manager-target='save']:enabled").click
          entry = find("[data-knowledge-id]", text: question)
          faq_id = Integer(entry["data-knowledge-id"])
          assert_selector "[data-knowledge-id='#{faq_id}'] [data-state='private']"
          find("[data-knowledge-id='#{faq_id}'] button[aria-label='Share knowledge']:enabled").click
        end
        find(confirm).click
        assert_selector "[data-knowledge-id='#{faq_id}'] [data-state='shared']", wait: 10
        visit room_path(@room, ui_locale: :en)
        assert_selector "#{root}[data-dialogue-product-status-role-value='owner']", visible: :all
      end
      Capybara.using_session(:dia6_peer) do
        # Warden.login_as targets the next request across sessions. Background
        # requests from the owner must never consume the customer login.
        Capybara.current_session.reset!
        visit root_path
        page.driver.browser.manage.delete_all_cookies
        visit new_user_session_path
        fill_in "Email", with: @peer.email
        fill_in "Password", with: "test-password-123"
        click_button "Log in"
        assert_current_path root_path, ignore_query: true, wait: 10
        visit room_path(@room, ui_locale: :en)
        assert_selector "#{root}[data-dialogue-product-status-role-value='customer']", visible: :all
      end
      Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
        assert_no_difference ["AiUsageReservation.count", "AiDialogueIntakeActivationEvent.count",
          "AiDialogueSimulation.count", "Message.count"] do
          open_settings.call
          within(root) do
            product_action("configure", "Configure or edit automation")
            find("[data-option='operator']").click
            assert_selector "#sd-option-operator:not([inert]) li", count: AiWorkspace::DialogueConfiguration::REQUIRED_ESCALATIONS.size
            find("#sd-product-answer-language + .sd-ui-select [role='combobox']").click
            find("#sd-product-answer-language-options [role='option']", text: /English/).click
            {"budget" => "0.10", "turns" => "1", "duration" => "300", "timezone" => "Etc/UTC"}.each do |target, value|
              find("[data-dialogue-product-status-target='#{target}']").set(value)
            end
            find("[data-window-day]").set("5")
            find("[data-window-from]").set("10:00")
            find("[data-window-until]").set("18:00")
            product_action("review", "Review exact settings")
            assert_text goal
            assert_text "Limited automation"
            assert_selector "[data-dialogue-product-status-target='reviewFacts'] dt", text: "Unique FAQ entries"
            assert_selector "[data-faq-list] summary", text: "Friday hours?"
            find("[data-faq-list] summary").click
            assert_selector "[data-faq-list] p", text: "The workshop opens on Fridays from 10:00 to 18:00 UTC."
            assert_selector "[data-faq-list] p", text: "K#{faq_id}"
            product_action("apply", "Save reviewed setup")
          end
          # Do not retry a potentially committed PATCH. Separate publication,
          # authoritative reload and browser rendering in failure evidence.
          actions = []
          recorder = lambda do |*args|
            data = args.last
            if data[:controller] == "RoomAiDialogueSetupsController"
              actions << [data[:action], data[:status], data[:exception]&.first]
            end
          end
          ActiveSupport::Notifications.subscribed(recorder, "process_action.action_controller") do
            find(confirm).click
            assert_no_selector "#sd-confirm-dialog[open]", visible: :all
            assert_no_selector "#{root}[aria-busy='true']", visible: :all, wait: 10
          end
          visible_state = page.evaluate_script(<<~JS)
            (() => {
              const panel = document.querySelector("#sd-dialogue-product-status")
              const labels = JSON.parse(panel.dataset.dialogueProductStatusCopyValue)
              const text = panel.querySelector("[data-dialogue-product-status-target='status']").textContent
              return Object.keys(labels).find(k => labels[k] === text) || "no_status"
            })()
          JS
          actions << visible_state
          row = AiDialoguePolicyRevision.find_by(room: @room, user: @owner, revision: 1)
          assert row, "No signed revision after confirmation: #{actions.inspect}"
          state = AiWorkspace::DialoguePolicyStore.new.read_product_setup(actor: @owner, room: @room)
          assert_equal :configured, state[:status], "Published setup not current: #{actions.inspect}"
          assert_equal "auto_limited", state[:configured_mode]
          assert has_selector?("#{root} [data-automation-mode='auto_limited']", text: "Limited automation", wait: 10),
            "Published but missing in owner panel: #{actions.inspect}"
          assert row.pilot_live?
          assert_equal [faq_id], row.snapshot.configuration.knowledge_receipt.fetch("ids")
          Capybara.using_session(:dia6_peer) do
            open_settings.call
            within(peer) do
              assert_text "Fri 10:00–18:00"
              assert_text "0.1 USD"
              assert_no_text goal
              product_action("agree", "Agree to this automation revision")
            end
            assert_selector "#sd-confirm-message", text: "0.1 USD"
            assert_no_selector "#sd-confirm-message", text: goal
            find("#sd-confirm-dialog[open] [data-confirm-cancel]").click
            assert_no_selector "#sd-confirm-dialog[open]"
            assert_empty row.ai_dialogue_consent_events.reload
            within(peer) { product_action("agree", "Agree to this automation revision") }
            find(confirm).click
            assert_selector "#{peer} dl", text: "Agreed", wait: 10
            visit room_path(@room, ui_locale: :en)
            open_settings.call
            assert_selector "#{peer} dl", text: "Agreed", wait: 10
            find("#sd-room-dialogue-automation > summary").click
            assert_no_selector "#{peer} dl dt", visible: :all
            ENV.delete(scope_key)
            find("#sd-room-dialogue-automation > summary").click
            within(peer) do
              assert_text "The terms are no longer current"
              product_action("withdraw", "Withdraw agreement to this revision")
            end
            find(confirm).click
            assert_selector "#{peer} dl", text: "Withdrawn", wait: 10
            assert_no_selector "#{peer} [data-dialogue-product-status-target='agree']"
          end
          assert_equal [true, false], row.ai_dialogue_consent_events.order(:id).map(&:granted?)
        end
      end
    end
  ensure
    previous&.each { |key, value| ENV[key] = value }
    page.current_window.resize_to(1400, 1000)
  end

  def product_action(target, label)
    button = find("button[data-dialogue-product-status-target='#{target}']:not([disabled])")
    assert_equal label, button["aria-label"]
    button.click
  end

  test "owner reviews explicit settings cancels saves reloads and stops without runtime effects" do
    goal = "Collect staging quantity validation evidence. No production fix, price or deadline is approved."
    assets = AiWorkspace::KnowledgeAssets.new
    faq = assets.create!(room: @room, actor: @owner,
      text: "FAQ/1\nQ: What evidence do you need?\nA: A redacted staging request with the quantity.")
    assets.share!(room: @room, actor: @owner, id: faq.id, expected_revision: faq.lock_version, confirmed: true)
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1, content: goal)
    visit room_path(@room, ui_locale: :en)
    draft = "Please share a redacted staging POST /orders request for the zero quantity case. No price or deadline is approved."
    fill_in "chat-text", with: draft
    before = [AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialogueSimulation.count, @room.messages.count, Notification.count]
    revisions = AiDialoguePolicyRevision.count
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    find("#sd-room-dialogue-automation > summary").click
    root = "#sd-dialogue-product-status"
    within(root) do
      product_action("configure", "Configure or edit automation")
      assert_selector "[data-meter='settings'][data-state='blocked'] strong", text: "0%"
      assert_selector "[data-meter='context'] strong", text: "50%"
      find(".sd-setup-progress summary").send_keys(:space)
      find("[data-check='budget']").click
      assert page.evaluate_script("document.activeElement.matches('[data-dialogue-product-status-target=budget]')")
      find(".sd-setup-progress summary").send_keys(:space)
      # The native field stays empty during the whole collapse. Wait for the
      # checklist to leave the layout before clicking the moving language picker.
      assert_no_selector ".sd-setup-progress [data-check='budget']", visible: true
      assert_field "sd-product-answer-language", with: "", visible: :all
      picker = "#sd-product-answer-language + .sd-ui-select [role='combobox']"
      find(picker).click
      assert_selector "#{picker}[aria-expanded='true']"
      find("#sd-product-answer-language-options [role='option']", text: /English/).click
      assert_field "sd-product-answer-language", with: "en", visible: :all
      find("[data-dialogue-product-status-target='budget']").set("0.10")
      find("[data-dialogue-product-status-target='turns']").set("2")
      find("[data-dialogue-product-status-target='duration']").set("300")
      find("[data-window-day]").set("1")
      find("[data-window-from]").set("00:00")
      find("[data-window-until]").set("24:00")
      # The visible timezone placeholder is not a submitted value.
      assert_equal "", find("[data-dialogue-product-status-target='timezone']").value
      product_action("review", "Review exact settings")
      status = "#{root} [data-dialogue-product-status-target='status']"
      assert_selector status, text: "Check the language, limits, time zone and non-overlapping schedule."
      assert_equal true, page.evaluate_script("document.activeElement.matches(arguments[0])", status)
      assert_equal true, page.evaluate_script(<<~JS, status)
        (() => {
          const node = document.querySelector(arguments[0])
          const r = node.getBoundingClientRect()
          return r.width > 0 && r.height > 0 &&
            node.contains(document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2))
        })()
      JS
      assert_no_selector "[data-dialogue-product-status-target='apply']"
      assert_equal revisions, AiDialoguePolicyRevision.count
      assert_equal before, [AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialogueSimulation.count, @room.messages.count, Notification.count]
      assert_field "Spending ceiling (USD)", with: "0.10"
      assert_field "Maximum turns", with: "2"
      find("[data-dialogue-product-status-target='timezone']").set("Etc/UTC")
      assert_no_selector status
      product_action("cancelEdit", "Close settings editor; keep unsaved choices")
      product_action("configure", "Configure or edit automation")
      assert_field "Spending ceiling (USD)", with: "0.10"
      assert_field "Maximum turns", with: "2"
      assert_field "sd-product-answer-language", with: "en", visible: :all
      product_action("review", "Review exact settings")
      assert_text goal
      assert_text "0.1 USD"
      begin
        page.current_window.resize_to(390, 844)
        find("[data-faq-trial]").set("Can you promise a price?")
        assert_selector "[data-faq-result]", text: "No exact answer. Hand off to an operator."
        find("[data-faq-trial]").set("What evidence do you need?")
        assert_selector "[data-faq-result]", text: "A redacted staging request with the quantity."
        assert_selector "[data-faq-result]", text: "K#{faq.id}"
        pilot_frame("faq-preview-en", "faq")
        assert_selector "[data-meter][data-state='complete'] strong", text: "100%", count: 2
        pilot_frame("progress-en", "progress")
      ensure
        page.current_window.resize_to(1400, 1000)
      end
      product_action("apply", "Save reviewed setup")
    end
    assert_selector "#sd-confirm-dialog[open]"
    assert_selector "#{root} [data-dialogue-product-status-target='fields'][inert]", visible: :all
    assert_selector "#{root} button[data-dialogue-product-status-target='apply'][disabled]", visible: :all
    find("#sd-confirm-dialog [data-confirm-cancel]").click
    assert_selector "#{root} button[data-dialogue-product-status-target='apply']:not([disabled])"
    assert_equal revisions, AiDialoguePolicyRevision.count
    within(root) do
      find("[data-dialogue-product-status-target='turns']").set("3")
      assert_selector "[data-meter='settings'][data-state='pending'] strong", text: "83%"
      assert_selector "[data-meter='context'][data-state='pending'] strong", text: "50%"
      assert_empty find("[data-faq-trial]", visible: :all).value
      assert_no_selector "[data-faq-list] summary", visible: :all
      assert_no_selector "[data-dialogue-product-status-target='apply']"
      product_action("review", "Review exact settings")
      assert_text goal
      product_action("apply", "Save reviewed setup")
    end
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    within(root) do
      assert_selector "[data-automation-mode='suggest']", text: "Suggest"
      product_action("configure", "Configure or edit automation")
      assert_field "Maximum turns", with: "3"
      assert_selector "[data-dialogue-product-status-target='fields']:not([inert])"
      assert_selector "#sd-product-answer-language:not([disabled])", visible: :all
      assert_selector "#sd-product-answer-language + .sd-ui-select [role='combobox']:not([disabled])"
      assert_selector "button[data-dialogue-product-status-target='review']:not([disabled])"
      assert_selector "button[data-dialogue-product-status-target='apply'][hidden][disabled]", visible: :all
      product_action("cancelEdit", "Close settings editor; keep unsaved choices")
      product_action("stop", "Stop automation setup")
    end
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    within(root) { assert_selector "[data-automation-mode='off']", text: "Off" }
    assert_equal revisions + 2, AiDialoguePolicyRevision.count
    assert_equal before, [AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialogueSimulation.count, @room.messages.count, Notification.count]
    click_button "Close writing settings"
    assert_field "chat-text", with: draft
  end

  test "actual peer reviews current terms cancels grants rejects stale and withdraws after goal change" do
    # Use the peer as the signed-in actor, and a product revision published
    # by the other actual member. The private goal must never be projected.
    private_goal = "Internal staging order estimate; supplier price remains private and unapproved."
    AiConversationGoal.create!(room: @room, user: @peer, revision: 1, active: true, purpose: private_goal)
    goal = "Collect redacted staging POST /orders zero quantity validation evidence; no production fix, price or deadline approved."
    RoomAiInstructionRevision.create!(room: @room, editor: @peer, revision_number: 1, content: goal)
    store = AiWorkspace::DialoguePolicyStore.new
    selection = {expected_revision: 0, preset: "clarify_and_handoff_v1", locale: "en",
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC", windows: [[1, 0, 1440]]),
      goal_source: "room_instructions", use_instruction: true}
    reviewed = store.review_product_preset!(actor: @peer, room: @room, **selection)
    store.apply_product_preset!(actor: @peer, room: @room, confirmed: true,
      review_token: reviewed.fetch(:review_token), **selection)
    visit room_path(@room, ui_locale: :en)
    draft = "I can reproduce HTTP 422 with zero quantity in staging. Please confirm the validation rule; no price or deadline is approved."
    fill_in "chat-text", with: draft
    before = [AiUsageReservation.count, AiDialogueSimulation.count, @room.messages.count, Notification.count, AiDialogueOwnerReceipt.count]
    decisions = AiDialogueConsentEvent.count
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    find("#sd-room-dialogue-automation > summary").click
    root = "#sd-dialogue-product-peer-terms"
    within(root) do
      assert_text "Not decided"
      assert_text "0.1 USD"
      assert_text "Mon 00:00–24:00"
      assert_text "Payment or refund"
      assert_no_text private_goal
      assert_no_text goal
      product_action("agree", "Agree to this automation revision")
    end
    assert_selector "#sd-confirm-dialog[open]"
    assert_selector "#{root} button[data-dialogue-product-status-target='agree'][disabled]", visible: :all
    find("#sd-confirm-dialog[open] [data-confirm-cancel]").click
    assert_selector "#{root} button[data-dialogue-product-status-target='agree']:not([disabled])"
    assert_equal decisions, AiDialogueConsentEvent.count
    within(root) { product_action("agree", "Agree to this automation revision") }
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    assert_selector "#{root} dl", text: "Agreed"
    assert_selector "#{root} button[data-dialogue-product-status-target='withdraw']:not([disabled])"
    assert_no_selector "#{root} button[data-dialogue-product-status-target='agree']"
    assert_equal decisions + 1, AiDialogueConsentEvent.count
    # A replacement revision makes the old event/revision pair stale.
    next_selection = selection.merge(expected_revision: 1, max_turns: 3)
    reviewed = store.review_product_preset!(actor: @peer, room: @room, **next_selection)
    store.apply_product_preset!(actor: @peer, room: @room, confirmed: true,
      review_token: reviewed.fetch(:review_token), **next_selection)
    within(root) { product_action("withdraw", "Withdraw agreement to this revision") }
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    assert_selector "#sd-dialogue-product-status [role='status']", text: "Settings changed."
    assert_equal decisions + 1, AiDialogueConsentEvent.count
    within("#sd-dialogue-product-status") { product_action("retry", "Check current settings again") }
    within(root) do
      assert_text "Not decided"
      product_action("agree", "Agree to this automation revision")
    end
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    assert_selector "#{root} dl", text: "Agreed"
    # A goal change invalidates terms and future grant, but never removes
    # the member's ability to withdraw an already-recorded agreement.
    RoomAiInstructionRevision.create!(room: @room, editor: @peer, revision_number: 2,
      content: "Verify a redacted reproduction and clarify the validation rule. Production behavior and commercial terms remain unapproved.")
    find("#sd-room-dialogue-automation > summary").click
    assert_no_selector "#{root} dl dt", visible: :all
    find("#sd-room-dialogue-automation > summary").click
    within(root) do
      assert_text "The terms are no longer current"
      assert_no_text "0.1 USD"
      assert_no_selector "button[data-dialogue-product-status-target='agree']"
      product_action("withdraw", "Withdraw agreement to this revision")
    end
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    assert_selector "#{root} dl", text: "Withdrawn"
    assert_equal decisions + 3, AiDialogueConsentEvent.count
    assert_equal before, [AiUsageReservation.count, AiDialogueSimulation.count, @room.messages.count, Notification.count, AiDialogueOwnerReceipt.count]
    click_button "Close writing settings"
    assert_field "chat-text", with: draft
    assert_no_selector "#{root} dl dt", visible: :all
  end

  # Measure real product state, not artificially unhidden controls. Reuse the
  # existing responsive matrix and theme measurement approach, and don't
  # publish/agree/stop through the UI during this geometry-only scenario.
  def assert_product_rail_geometry(description)
    geometry = page.evaluate_script(<<~JS)
      (() => {
        const root = document.querySelector("#sd-dialogue-product-status")
        const sheet = root.closest("dialog")
        const visible = el => el.getClientRects().length > 0 &&
          !el.closest("[hidden],[inert]") && getComputedStyle(el).visibility !== "hidden"
        const rect = el => el.getBoundingClientRect()
        const tabs = [...sheet.querySelectorAll(".sd-workspace-tabs > :is(a,button)")].filter(visible)
        const rails = [...root.querySelectorAll(".sd-dialogue-peer-review__actions")].filter(visible)
          .map(rail => {
            const style = getComputedStyle(rail)
            const buttons = [...rail.querySelectorAll("button")].filter(visible)
            return {count: buttons.length, wrap: style.flexWrap, direction: style.flexDirection,
              local: ["auto","scroll"].includes(style.overflowX),
              rows: new Set(buttons.map(b => Math.round(rect(b).top))).size,
              targets: buttons.every(b => rect(b).width >= 43.5 && rect(b).height >= 43.5),
              icons: buttons.every(b => {
                const icon = b.querySelector(".sd-icon")
                const caption = b.querySelector("span")
                return icon && caption && rect(icon).height > parseFloat(getComputedStyle(caption).fontSize)
              }),
              names: buttons.every(b => (b.getAttribute("aria-label") || "").trim().length > 0),
              contained: rect(rail).width <= root.clientWidth + 1}
          })
        return {viewport: innerWidth, document: document.documentElement.scrollWidth,
          root: root.clientWidth, rootScroll: root.scrollWidth,
          sheet: sheet.clientWidth, rails,
          uniformTabs: tabs.length > 1 && tabs.every(tab =>
            Math.abs(rect(tab).width - rect(tabs[0]).width) < 1 &&
            Math.abs(rect(tab).top - rect(tabs[0]).top) < 1 &&
            rect(tab).width >= 44 && rect(tab).height >= 44),
          hiddenActive: [...root.querySelectorAll("button:not([disabled]),input:not([disabled]),select:not([disabled])")]
            .filter(el => el.closest("[hidden],[inert]")).filter(el => {
              const previous = document.activeElement
              el.focus({preventScroll:true})
              const entered = document.activeElement === el
              if (entered) previous?.focus({preventScroll:true})
              return entered
            }).length}
      })()
    JS
    assert_operator geometry.fetch("document"), :<=, geometry.fetch("viewport") + 1, "#{description}: #{geometry.inspect}"
    assert_operator geometry.fetch("rootScroll"), :<=, geometry.fetch("root") + 1, "#{description}: #{geometry.inspect}"
    assert_operator geometry.fetch("root"), :<=, geometry.fetch("sheet") + 1, "#{description}: #{geometry.inspect}"
    assert geometry.fetch("uniformTabs"), description if geometry.fetch("viewport") <= 620
    assert_equal 0, geometry.fetch("hiddenActive"), description
    assert geometry.fetch("rails").any?, description
    geometry.fetch("rails").each do |rail|
      assert_operator rail.fetch("count"), :>, 0, "#{description}: #{rail.inspect}"
      assert_equal "nowrap", rail.fetch("wrap"), "#{description}: #{rail.inspect}"
      assert_equal "row", rail.fetch("direction"), "#{description}: #{rail.inspect}"
      assert_equal 1, rail.fetch("rows"), "#{description}: #{rail.inspect}"
      %w[local targets icons names contained].each do |key|
        assert rail.fetch(key), "#{description}: #{key} #{rail.inspect}"
      end
    end
  end

  test "product setup and peer rails stay contained across viewport themes and locales without mutations" do
    goal = "Collect the redacted staging POST /orders reproduction, verify HTTP 422 for zero quantity, and clarify the validation rule. Do not promise a production fix, price or deadline."
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1, content: goal)
    store = AiWorkspace::DialoguePolicyStore.new
    selection = {expected_revision: 0, preset: "clarify_and_handoff_v1", locale: "en",
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC", windows: [[1, 0, 1440]]),
      goal_source: "room_instructions", use_instruction: true}
    [@owner, @peer].each do |actor|
      reviewed = store.review_product_preset!(actor: actor, room: @room, **selection)
      store.apply_product_preset!(actor: actor, room: @room, confirmed: true,
        review_token: reviewed.fetch(:review_token), **selection)
    end
    before = [AiDialoguePolicyRevision.count, AiDialogueConsentEvent.count, AiUsageReservation.count,
      AiDialogueSimulation.count, @room.messages.count, Notification.count, AiDialogueOwnerReceipt.count]
    drafts = {
      "en" => "The staging request returns HTTP 422 for zero quantity. Please confirm the validation rule before any quote.",
      "ru" => "Запрос на стенде возвращает HTTP 422 при нулевом количестве. Уточните правило валидации до согласования цены.",
      "es" => "La solicitud de pruebas devuelve HTTP 422 con cantidad cero. Confirma la regla de validación antes de presupuestar.",
      "hy" => "Փորձարկման հարցումը զրոյական քանակի դեպքում վերադարձնում է HTTP 422։ Խնդրում եմ հաստատել ստուգման կանոնը մինչև գնի համաձայնեցումը։"
    }
    ns = "ui.dialogue_automation.product"
    root = "#sd-dialogue-product-status"
    %w[en ru es hy].each do |locale|
      page.current_window.resize_to(1440, 900)
      visit room_path(@room, ui_locale: locale)
      fill_in "chat-text", with: drafts.fetch(locale)
      find(".sd-g1-workspace-launch").click
      find("#sd-mobile-workspace [data-workspace-tab='room']").click
      assert_selector "#ai-room-settings[open][data-view='room']"
      find("#sd-room-dialogue-automation > summary").send_keys(:space)
      assert_selector "#{root} [data-automation-mode='suggest']"
      assert_selector "#{root} button[data-dialogue-product-status-target='agree']:not([disabled])"
      %w[configure stop agree].each do |action|
        button = find("#{root} button[data-dialogue-product-status-target='#{action}']:not([disabled])")
        assert_equal I18n.t("#{ns}.#{action}", locale: locale), button["aria-label"]
      end
      assert_selector "#{root} [data-dialogue-product-status-target='editor'][hidden][inert]", visible: :all
      widths = locale == "en" ? [320, 360, 390, 400, 430, 600, 768, 1024, 1440, 1920] : [320, 1440]
      widths.each do |width|
        page.current_window.resize_to(width, 900)
        assert_product_rail_geometry("#{locale} #{width}px saved/peer terms")
      end
      within(root) { product_action("configure", I18n.t("#{ns}.configure", locale: locale)) }
      assert_selector "#{root} [data-dialogue-product-status-target='peerPanel'][hidden][inert]", visible: :all
      assert_selector "#{root} [data-dialogue-product-status-target='editor']:not([hidden])"
      %w[review cancelEdit].zip(%w[review close_editor]).each do |action, key|
        button = find("#{root} button[data-dialogue-product-status-target='#{action}']:not([disabled])")
        assert_equal I18n.t("#{ns}.#{key}", locale: locale), button["aria-label"]
      end
      assert_selector "#{root} [data-dialogue-product-status-target='apply'][hidden][disabled]", visible: :all
      widths.each do |width|
        page.current_window.resize_to(width, 900)
        assert_product_rail_geometry("#{locale} #{width}px editor")
      end
      # Theme attribute measurement follows the established room disclosure
      # test. This is computed style evidence, not a screenshot/contrast claim.
      page.current_window.resize_to(390, 844)
      original = page.evaluate_script("document.documentElement.getAttribute('data-theme')")
      colors = []
      begin
        %w[dark light system].each do |theme|
          page.execute_script("document.documentElement.setAttribute('data-theme', arguments[0])", theme)
          assert_product_rail_geometry("#{locale} 390px #{theme}")
          colors << page.evaluate_script("getComputedStyle(document.querySelector('#sd-dialogue-product-status [data-dialogue-product-status-target=budget]')).backgroundColor")
        end
        refute_equal colors[0], colors[1], "#{locale}: dark/light field surface"
      ensure
        page.execute_script("if (arguments[0] === null) document.documentElement.removeAttribute('data-theme'); else document.documentElement.setAttribute('data-theme', arguments[0])", original)
      end
      picker = find("#sd-product-answer-language + .sd-ui-select [role='combobox']")
      picker.send_keys(:space)
      assert_selector "#sd-product-answer-language-options[role='listbox'] [role='option']", count: 5
      picker.send_keys(:escape)
      assert_selector "#ai-room-settings[open][data-view='room']"
      assert_selector "#{root} [data-dialogue-product-status-target='editor']:not([hidden])"
      assert_selector "#sd-product-answer-language + .sd-ui-select [aria-expanded='false']"
      assert_equal true, page.evaluate_script(
        "document.activeElement.matches('#sd-product-answer-language + .sd-ui-select [role=combobox]')")
      assert_field "sd-product-answer-language", with: "en", visible: :all
      within(root) { product_action("cancelEdit", I18n.t("#{ns}.close_editor", locale: locale)) }
      find("#sd-room-dialogue-automation > summary").send_keys(:space)
      assert_no_selector "#{root} [data-dialogue-product-status-target='facts'] dt", visible: :all
      assert_no_selector "#{root} [data-dialogue-product-status-target='peerFacts'] dt", visible: :all
      find("#ai-room-settings .sd-ai-sheet-close").click
      assert_no_selector "#ai-room-settings[open]"
      assert_field "chat-text", with: drafts.fetch(locale)
      assert_equal before, [AiDialoguePolicyRevision.count, AiDialogueConsentEvent.count, AiUsageReservation.count,
        AiDialogueSimulation.count, @room.messages.count, Notification.count, AiDialogueOwnerReceipt.count]
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  # The editor reads setup and peer terms, then the pending result. Wait for
  # the committed UI state, not just the first visible parent during loading.
  def await_pending_result
    selector = "#sd-dialogue-product-status:not([aria-busy='true']) " \
      "#sd-dialogue-product-result:not([hidden]):not([inert]) [data-dialogue-product-status-target='discard']:enabled"
    return if has_selector?(selector, wait: 10)

    state = page.evaluate_script(<<~JS)
      (() => {
        const root = document.querySelector("#sd-dialogue-product-status")
        if (!root) return "panel missing"
        const labels = JSON.parse(root.dataset.dialogueProductStatusCopyValue)
        const status = root.querySelector("[data-dialogue-product-status-target='status']").textContent
        return {open: root.closest("details").open, busy: root.getAttribute("aria-busy"),
          status: Object.keys(labels).find(k => labels[k] === status) || "other",
          hidden: root.querySelector("#sd-dialogue-product-result")?.hidden}
      })()
    JS
    flunk "Pending preview did not become actionable: #{state.inspect}"
  end

  def seed_pending_product_preview!
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify the redacted staging POST /orders HTTP 422 reproduction; no price or production change is approved.")
    store = AiWorkspace::DialoguePolicyStore.new
    args = {actor: @owner, room: @room}
    selection = {expected_revision: 0, preset: "clarify_and_handoff_v1", locale: "en",
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC", windows: (1..7).map { |day| [day, 0, 1440] }),
      goal_source: "room_instructions", use_instruction: true}
    reviewed = store.review_product_preset!(**args, **selection)
    store.apply_product_preset!(**args, **selection, confirmed: true, review_token: reviewed.fetch(:review_token))
    grant = store.record_product_peer_consent!(actor: @peer, room: @room, owner_id: @owner.id,
      expected_revision: 1, expected_event_id: nil, granted: true, confirmed: true)
    store.set_product_intake_activation!(**args, expected_revision: 1,
      expected_consent_event_id: grant, expected_activation_event_id: nil, enabled: true, confirmed: true)
    travel 2.seconds
    source = @room.messages.create!(user: @peer,
      body: "The staging request with zero quantity returns HTTP 422. Please clarify the expected behavior; no estimate or deadline is approved.")
    travel 3.seconds
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    evidence = AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(**args)
    journal = AiWorkspace::DialogueSimulationJournal.new
    journal.record_next_product_result!(**args, evidence: evidence, confirmed: true,
      body: JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
        "facts" => [{"id" => "request_clarified", "state" => "unknown", "value" => nil, "source_ref" => nil}]))
    question = journal.read_product_result!(**args, id: evidence.run_id).question
    [source, question]
  end

  test "pending product preview is compact localized discard only and clears stale content" do
    source, question = seed_pending_product_preview!
    draft = "Please send the redacted staging request so I can confirm the validation rule before discussing a fix."
    before = [AiUsageReservation.count, AiDialogueSimulation.count, AiDialogueConsentEvent.count,
      AiDialogueIntakeActivationEvent.count, @room.messages.count, Notification.count]
    events = AiDialogueSimulationEvent.count
    root = "#sd-dialogue-product-status"
    result = "#sd-dialogue-product-result"
    fold = "#sd-room-dialogue-automation"
    ns = "ui.dialogue_automation.product"
    page.current_window.resize_to(390, 844)
    visit room_path(@room, ui_locale: :en)
    fill_in "chat-text", with: draft
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    find("#{fold} > summary").click
    await_pending_result
    within(result) do
      assert_text question
      assert_text I18n.t("#{ns}.result_pending", locale: :en)
      product_action("discard", I18n.t("#{ns}.discard_result", locale: :en))
    end
    assert_selector "#sd-confirm-dialog[open]"
    find("#sd-confirm-dialog [data-confirm-cancel]").click
    assert_selector "#{result} button[data-dialogue-product-status-target='discard']:not([disabled])"
    assert_equal events, AiDialogueSimulationEvent.count
    [320, 360, 390, 400, 430, 600, 768, 1024, 1440, 1920].each do |width|
      page.current_window.resize_to(width, 900)
      assert_product_rail_geometry("pending preview #{width}px")
    end
    page.current_window.resize_to(390, 844)
    find("#{fold} > summary").click
    assert_selector "#{result}[hidden][inert]", visible: :all
    assert_equal "", find("#{result} [data-dialogue-product-status-target='resultQuestion']", visible: :all).text(:all)
    source.update_columns(body: "Correction: staging reproduction is withdrawn. No price or implementation is approved.")
    find("#{fold} > summary").click
    await_pending_result
    within(result) do
      assert_text I18n.t("#{ns}.result_unavailable", locale: :en)
      assert_no_text question
      product_action("discard", I18n.t("#{ns}.discard_result", locale: :en))
    end
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    assert_selector "#{result}[hidden][inert]", visible: :all
    assert_selector "#{root} [data-automation-mode='suggest']"
    assert_equal events + 1, AiDialogueSimulationEvent.count
    assert_equal before, [AiUsageReservation.count, AiDialogueSimulation.count, AiDialogueConsentEvent.count,
      AiDialogueIntakeActivationEvent.count, @room.messages.count, Notification.count]
    click_button "Close writing settings"
    assert_field "chat-text", with: draft
  ensure
    travel_back
    page.current_window.resize_to(1400, 1000)
  end

  test "pending preview localizes controls follows themes and aborts confirmation on a room stream" do
    source, question = seed_pending_product_preview!
    before = [AiUsageReservation.count, AiDialogueSimulation.count, AiDialogueSimulationEvent.count,
      AiDialoguePolicyRevision.count, AiDialogueConsentEvent.count, AiDialogueIntakeActivationEvent.count,
      AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count, @room.messages.count, Notification.count]
    drafts = {
      "en" => "Please share a redacted staging request for the zero quantity case before we discuss a fix or a price.",
      "ru" => "Пришлите обезличенный запрос со стенда для нулевого количества, прежде чем обсуждать исправление и цену.",
      "es" => "Comparte una solicitud anonimizada del entorno de pruebas con cantidad cero antes de hablar de la solución o del precio.",
      "hy" => "Խնդրում եմ ուղարկել փորձարկման ապանձնավորված հարցումը զրոյական քանակով՝ մինչև շտկումը կամ գինը քննարկելը։"
    }
    ns = "ui.dialogue_automation.product"
    result = "#sd-dialogue-product-result"
    fold = "#sd-room-dialogue-automation"
    root = "#sd-dialogue-product-status"
    discard = "#{result} button[data-dialogue-product-status-target='discard']"
    page.current_window.resize_to(390, 844)
    %w[ru es hy en].each do |locale|
      visit room_path(@room, ui_locale: locale)
      fill_in "chat-text", with: drafts.fetch(locale)
      find(".sd-g1-workspace-launch").click
      find("#sd-mobile-workspace [data-workspace-tab='room']").click
      find("#{fold} > summary").click
      await_pending_result
      within(result) do
        assert_text I18n.t("#{ns}.result_title", locale: locale)
        assert_text I18n.t("#{ns}.result_pending", locale: locale)
        # The reviewed script language is English, independent of UI locale.
        assert_text question
        assert_selector "button[data-dialogue-product-status-target='discard']:not([disabled])",
          text: I18n.t("#{ns}.discard_result_short", locale: locale)
      end
      assert_equal I18n.t("#{ns}.discard_result", locale: locale), find(discard)["aria-label"]
      original = page.evaluate_script("document.documentElement.getAttribute('data-theme')")
      colors = []
      begin
        %w[dark light system].each do |theme|
          page.execute_script("document.documentElement.setAttribute('data-theme', arguments[0])", theme)
          assert_product_rail_geometry("pending #{locale} 390px #{theme}")
          colors << page.evaluate_script("getComputedStyle(document.querySelector(arguments[0])).color", "#{result} [data-dialogue-product-status-target='resultQuestion']")
        end
        refute_equal colors[0], colors[1], "#{locale}: pending question dark/light text"
      ensure
        page.execute_script("if (arguments[0] === null) document.documentElement.removeAttribute('data-theme'); else document.documentElement.setAttribute('data-theme', arguments[0])", original)
      end
      find(discard).send_keys(:space)
      assert_selector "#sd-confirm-dialog[open] #sd-confirm-message", text: I18n.t("#{ns}.confirm_discard_result", locale: locale)
      assert_selector "#sd-confirm-dialog[open] [data-confirm-accept]", text: I18n.t("#{ns}.discard_result_short", locale: locale)
      find("#sd-confirm-dialog [data-confirm-cancel]").send_keys(:escape)
      assert_no_selector "#sd-confirm-dialog[open]"
      assert_selector "#{discard}:not([disabled])"
      assert_equal true, page.evaluate_script("document.activeElement.matches(arguments[0])", discard)
      if locale == "en"
        # Emulate the browser media preference, not CSS-only inspection.
        begin
          page.driver.browser.execute_cdp("Emulation.setEmulatedMedia",
            features: [{name: "prefers-reduced-motion", value: "reduce"}])
          assert_equal true, page.evaluate_script("matchMedia('(prefers-reduced-motion: reduce)').matches")
          assert_equal "none", page.evaluate_script("getComputedStyle(document.querySelector(arguments[0])).animationName", result)
        ensure
          page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [])
        end
        find(discard).click
        assert_selector "#sd-confirm-dialog[open]"
        source.update_columns(body: "Correction: the staging reproduction is withdrawn; no implementation or price is approved.")
        # Deterministic browser-side replay of a real Turbo replacement
        # envelope; this exercises the stream handler, not cable delivery.
        page.execute_script(<<~JS, "message_#{source.id}")
          const id = arguments[0]
          const stream = document.createElement("turbo-stream")
          stream.setAttribute("action", "replace")
          stream.setAttribute("target", id)
          const template = document.createElement("template")
          template.content.append(document.getElementById(id).cloneNode(true))
          stream.append(template)
          document.body.append(stream)
        JS
        assert_no_selector "#sd-confirm-dialog[open]"
        assert_selector "#{result}[hidden][inert]", visible: :all
        assert_equal "", find("#{result} [data-dialogue-product-status-target='resultQuestion']", visible: :all).text(:all)
        within(root) do
          assert_text I18n.t("#{ns}.stale", locale: locale)
          product_action("retry", I18n.t("#{ns}.retry", locale: locale))
        end
        await_pending_result
        within(result) do
          assert_text I18n.t("#{ns}.result_unavailable", locale: locale)
          assert_no_text question
          assert_selector "button[data-dialogue-product-status-target='discard']:not([disabled])"
        end
      end
      find("#{fold} > summary").send_keys(:space)
      assert_selector "#{result}[hidden][inert]", visible: :all
      find("#ai-room-settings .sd-ai-sheet-close").click
      assert_no_selector "#ai-room-settings[open]"
      assert_field "chat-text", with: drafts.fetch(locale)
      assert_equal before, [AiUsageReservation.count, AiDialogueSimulation.count, AiDialogueSimulationEvent.count,
        AiDialoguePolicyRevision.count, AiDialogueConsentEvent.count, AiDialogueIntakeActivationEvent.count,
        AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count, @room.messages.count, Notification.count]
    end
  ensure
    travel_back
    page.current_window.resize_to(1400, 1000)
  end

  test "room stream during snapshot read refreshes once and keeps repeated invalidation fail closed" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify the staging POST /orders zero quantity validation; no production change, price or deadline is approved.")
    store = AiWorkspace::DialoguePolicyStore.new
    selection = {expected_revision: 0, preset: "clarify_and_handoff_v1", locale: "en",
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC", windows: [[1, 0, 1440]]),
      goal_source: "room_instructions", use_instruction: true}
    reviewed = store.review_product_preset!(actor: @owner, room: @room, **selection)
    store.apply_product_preset!(actor: @owner, room: @room, **selection, confirmed: true, review_token: reviewed.fetch(:review_token))
    before = [AiDialoguePolicyRevision.count, AiDialogueConsentEvent.count, AiUsageReservation.count,
      AiDialogueSimulation.count, AiDialogueSimulationEvent.count, AiDialogueIntakeActivationEvent.count,
      AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count, @room.messages.count, Notification.count]
    page.current_window.resize_to(400, 793)
    visit room_path(@room, ui_locale: :en)
    draft = "The staging request returns HTTP 422 for zero quantity. Please confirm the validation rule before any estimate."
    fill_in "chat-text", with: draft
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    root = "#sd-dialogue-product-status"
    fold = "#sd-room-dialogue-automation"
    stale = I18n.t("ui.dialogue_automation.product.stale", locale: :en)
    retry_label = I18n.t("ui.dialogue_automation.product.retry", locale: :en)
    # Keep real HTTP responses pending at the client boundary. Even responses
    # delivered after abort must not render or start another request chain.
    page.execute_script(<<~JS, root)
      const element = document.querySelector(arguments[0])
      const normalize = url => new URL(url, location.href).href
      const urls = ["Url", "PeerUrl", "ResultUrl"].map(key =>
        normalize(element.dataset["dialogueProductStatus" + key + "Value"]))
      const original = window.fetch
      const probe = window.dialogueReadProbe = {calls: [], releases: [], hold: true, original}
      probe.release = () => probe.releases.splice(0).forEach(resolve => resolve())
      probe.stream = () => {
        // Dispatch the stream lifecycle event synchronously without changing
        // room DOM or pretending that a Cable delivery occurred.
        const target = document.createElement("div")
        target.setAttribute("target", "messages-container")
        document.body.append(target)
        target.dispatchEvent(new CustomEvent("turbo:before-stream-render", {bubbles: true}))
        target.remove()
      }
      window.fetch = (url, options = {}) => {
        if (!urls.includes(normalize(url))) return original(url, options)
        probe.calls.push({method: options.method || "GET", signal: options.signal})
        if (!probe.hold) return original(url, options)
        const gate = new Promise(resolve => probe.releases.push(resolve))
        return Promise.all([original(url, {...options, signal: undefined}), gate]).then(([response]) => response)
      }
    JS

    find("#{fold} > summary").click
    assert_selector "#{root}[aria-busy='true']"
    assert_equal 2, page.evaluate_script("window.dialogueReadProbe.calls.length")
    page.execute_script("window.dialogueReadProbe.hold = false; window.dialogueReadProbe.stream()")
    assert_selector "#{root} [data-automation-mode='suggest']"
    assert_selector "#{root} button[data-dialogue-product-status-target='configure']:not([disabled])"
    assert_no_text stale
    assert_equal 5, page.evaluate_script("window.dialogueReadProbe.calls.length")
    assert_equal true, page.evaluate_script("window.dialogueReadProbe.calls.slice(0, 2).every(call => call.signal.aborted)")
    page.execute_script("window.dialogueReadProbe.release()")

    # The automatic refresh is bounded to one per read chain. Repeated
    # invalidation must not start unbounded GETs or enable mutations.
    find("#{fold} > summary").click
    assert_no_selector "#{root} [data-dialogue-product-status-target='facts'] dt", visible: :all
    page.execute_script("window.dialogueReadProbe.calls = []; window.dialogueReadProbe.hold = true")
    find("#{fold} > summary").click
    assert_selector "#{root}[aria-busy='true']"
    page.execute_script("window.dialogueReadProbe.stream(); window.dialogueReadProbe.stream()")
    within(root) do
      assert_text stale
      assert_no_selector "[data-automation-mode='suggest']"
      assert_no_selector "button[data-dialogue-product-status-target='configure']:not([disabled])"
      assert_no_selector "button[data-dialogue-product-status-target='stop']:not([disabled])"
    end
    assert_equal 4, page.evaluate_script("window.dialogueReadProbe.calls.length")
    assert_equal true, page.evaluate_script("window.dialogueReadProbe.calls.every(call => call.signal.aborted && call.method === 'GET')")
    page.execute_script("window.dialogueReadProbe.hold = false; window.dialogueReadProbe.release()")
    within(root) { product_action("retry", retry_label) }
    assert_selector "#{root} [data-automation-mode='suggest']"
    assert_selector "#{root} button[data-dialogue-product-status-target='stop']:not([disabled])"
    assert_equal 7, page.evaluate_script("window.dialogueReadProbe.calls.length")
    assert_equal true, page.evaluate_script("window.dialogueReadProbe.calls.every(call => call.method === 'GET')")
    click_button "Close writing settings"
    assert_field "chat-text", with: draft
    assert_equal before, [AiDialoguePolicyRevision.count, AiDialogueConsentEvent.count, AiUsageReservation.count,
      AiDialogueSimulation.count, AiDialogueSimulationEvent.count, AiDialogueIntakeActivationEvent.count,
      AiDialogueOwnerReceipt.count, AiDialogueOwnerTransportEvent.count, @room.messages.count, Notification.count]
  ensure
    page.execute_script("window.dialogueReadProbe?.release(); if (window.dialogueReadProbe?.original) window.fetch = window.dialogueReadProbe.original")
    page.current_window.resize_to(1400, 1000)
  end

  test "first business goal is an editable room draft until explicit save" do
    page.current_window.resize_to(390, 844)
    visit room_path(@room, ui_locale: :en)
    draft = "Can I book an evening English class?"
    fill_in "chat-text", with: draft
    before = [AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialoguePolicyRevision.count, @room.messages.count]
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    find("#sd-room-dialogue-automation > summary").click
    find(".sd-business-goal:not([inert]) summary").click
    assert_selector "[data-compose-goal]:disabled"
    assert_selector "[data-task='faq'][aria-pressed='true']"
    find("#sd-business-description").set("Online language school")
    find("[data-task='hours']").click
    assert_selector "[data-task-preview]", text: "Give opening hours"
    pilot_frame("business-goal-en", "starter")
    find("[data-compose-goal]").click
    editor = find("[data-room-ai-instructions-target='editor']")
    assert_equal "Online language school\nGive opening hours from approved FAQ. Refer exceptions to a person.", editor.value
    assert_equal 0, @room.ai_instruction_revisions.count
    editor.set(editor.value + " Never confirm bookings.")
    click_button "Save version"
    assert_selector ".sd-room-ai-instructions__status", text: "Version saved for room members", wait: 10
    assert_equal 1, @room.ai_instruction_revisions.count
    goal = AiWorkspace::RoomInstructionGoal.load!(room: @room, actor: @owner)
    assert_includes goal.purpose, "Never confirm bookings."
    click_button "Close writing settings"
    assert_field "chat-text", with: draft
    assert_equal before, [AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialoguePolicyRevision.count, @room.messages.count]
    visit room_path(@room, ui_locale: :en)
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    find("#sd-room-dialogue-automation > summary").click
    assert_selector "[data-dialogue-product-status-target='configure']:enabled"
    assert_no_selector ".sd-business-goal"
    product_action("configure", "Configure or edit automation")
    find("[data-dialogue-product-status-target='turns']").set("2")
    find("[data-option='limits']").click
    assert_selector "#sd-option-limits:not([inert]) [data-weekdays]"
    pilot_frame("setup-choices-en", "choices")
    find("[data-weekdays]").click
    assert_field "Spending ceiling (USD)", with: ""
    assert_field "Maximum turns", with: "2"
    assert_field "sd-product-answer-language", with: "en", visible: :all
    assert_equal "300", find("[data-dialogue-product-status-target='duration']").value
    assert_equal %w[1 2 3 4 5], all("[data-window-day]", count: 5).map(&:value)
    assert_equal ["09:00"], all("[data-window-from]", count: 5).map(&:value).uniq
    assert_equal ["18:00"], all("[data-window-until]", count: 5).map(&:value).uniq
    find("[data-option='operator']").send_keys(:space)
    assert_selector "#sd-option-operator:not([inert]) li", count: AiWorkspace::DialogueConfiguration::REQUIRED_ESCALATIONS.size
    find("[data-option='faq_link']").click
    assert_selector "#sd-option-operator[inert]", visible: :all
    find("#sd-option-faq_link [data-check='faq']").click
    assert_selector "dialog[open] [aria-controls='sd-ai-knowledge-panel'][aria-expanded='true']"
    # No private or conflicting price may silently become a shared FAQ.
    within("#sd-ai-knowledge-panel") do
      find("[data-ai-knowledge-manager-target='prices']:enabled").click
      input = "[data-ai-knowledge-manager-target='priceFile']"
      Tempfile.create(["prices", ".csv"]) do |file|
        file.write("Evening class;25.50;USD\r\nGroup;10;USD\nGROUP;15;USD\nBooks;1,000;USD\nTrial;5;???\n")
        file.flush
        find(input, visible: :all).set(file.path)
        assert_selector ".sd-price-rows button:disabled", count: 4
        assert_selector ".sd-price-rows button:enabled", count: 1
      end
      assert_no_selector "[data-knowledge-id]"
      row = find(".sd-price-rows button:enabled", text: "Evening class — 25.50 USD")
      page.execute_script("arguments[0].scrollIntoView({block:'center',behavior:'instant'})", row)
      pilot_frame("price-import-en", nil)
      row.click
      question = find("[data-ai-knowledge-manager-target='question']")
      assert_equal "How much does Evening class cost?", question.value
      question.set("How much is the evening class?")
      answer = find("[data-ai-knowledge-manager-target='text']")
      assert_equal "Evening class — 25.50 USD", answer.value
      answer.set("Evening class — 25.00 USD")
      find("[data-ai-knowledge-manager-target='save']:enabled").click
      entry = find("[data-knowledge-id]", text: "Evening class — 25.00 USD")
      assert_selector "[data-knowledge-id] [data-state='private']"
      assert_no_text "Group;10"
      entry.find("button[aria-label='Share knowledge']:enabled").click
    end
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    assert_selector "#sd-ai-knowledge-panel [data-knowledge-id] [data-state='shared']"
    price = AiKnowledgeAsset.find_by!(room_id: @room.id, owner_id: @owner.id)
    query = "How much is the evening class?"
    preview_price = lambda do
      visit room_path(@room, ui_locale: :en)
      find(".sd-g1-workspace-launch").click
      find("#sd-mobile-workspace [data-workspace-tab='room']").click
      find("#sd-room-dialogue-automation > summary").click
      product_action("configure", "Configure or edit automation")
      find("[data-option='limits']").click
      find("[data-weekdays]").click
      find("[data-dialogue-product-status-target='budget']").set("0.10")
      find("[data-dialogue-product-status-target='timezone']").set("Etc/UTC")
      product_action("review", "Review exact settings")
      find("[data-faq-trial]").set(query)
    end

    preview_price.call
    assert_selector "[data-faq-result]", text: "Evening class — 25.00 USD"
    assert_selector "[data-faq-result]", text: "K#{price.id}"
    assert_no_text "25.50 USD"
    # Exercise the same invalidation signal as a change in another tab.
    page.execute_script("document.dispatchEvent(new CustomEvent('ai-room-context:updated'))")
    assert_no_selector "[data-faq-result]", text: "25.00 USD", visible: :all
    assert_empty find("[data-faq-trial]", visible: :all).value
    assert_no_selector "[data-dialogue-product-status-target='apply']"

    assets = AiWorkspace::KnowledgeAssets.new
    conflict = assets.create!(room: @room, actor: @owner, text: "FAQ/1\nQ: #{query}\nA: Evening class — 40.00 USD")
    assets.share!(room: @room, actor: @owner, id: conflict.id, expected_revision: conflict.lock_version, confirmed: true)
    preview_price.call
    assert_selector "[data-faq-result]", text: "Duplicate question. An operator is needed."
    [price, conflict].each { |item| assert_selector "[data-faq-result]", text: "K#{item.id}" }
    assert_no_selector "[data-faq-note]", text: "Share your own FAQ"
    assert_no_selector "[data-dialogue-product-status-target='faq']", text: /(?:25|40)\.00 USD/, visible: :all
    assert_selector "[data-meter='context'][data-state='blocked']"
    pilot_frame("price-conflict-en", "faq")

    [price, conflict].each do |item|
      assets.revoke!(room: @room, actor: @owner, id: item.id, expected_revision: item.reload.lock_version)
    end
    preview_price.call
    assert_selector "[data-faq-result]", text: "No exact answer. Hand off to an operator."
    assert_no_selector "[data-faq-list] summary", visible: :all
    assert_no_selector "[data-dialogue-product-status-target='faq']", text: /(?:25|40)\.00 USD|K\d+/, visible: :all
    assert_selector "[data-meter='context'][data-state='blocked']"
    pilot_frame("price-withdrawn-en", "faq")
    assert_equal before, [AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialoguePolicyRevision.count, @room.messages.count]
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "normal fold reads shared goal and reloads applied setup without test controls or effects" do
    visit room_path(@room, ui_locale: :en)
    draft = "Please confirm whether staging POST /orders rejects zero quantity. No price or production change is approved."
    fill_in "chat-text", with: draft
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    assert_selector "#ai-room-settings[open][data-view='room']"
    root = "#sd-dialogue-product-status"
    fold = "#sd-room-dialogue-automation"
    assert_no_selector "#{root} [data-dialogue-product-status-target='facts'] dt", visible: :all
    before = [AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialogueSimulation.count,
      @room.messages.count, Notification.count]
    find("#{fold} > summary").click
    within(root) do
      assert_text "Not configured"
      assert_text "Required"
      assert_text "Configure automation"
      find("button[data-dialogue-product-status-target='goal']:not([disabled])").click
    end
    assert_selector "#ai-room-settings[open][data-view='instructions']"
    assert_selector ".sd-room-ai-instructions__fold[open]"
    click_button "Close writing settings"
    assert_no_selector "#ai-room-settings[open]"
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    assert_selector "#ai-room-settings[open][data-view='room']"
    find("#{fold} > summary").click unless has_selector?("#{fold}[open]", wait: 0)
    assert_selector "#{fold}[open]"
    assert_no_selector "#sd-dialogue-peer-review, #sd-dialogue-owner-editor", visible: :all
    find("#{fold} > summary").click
    assert_no_selector "#{root} [data-dialogue-product-status-target='facts'] dt", visible: :all
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Collect staging quantity validation evidence. Do not promise a production fix, price or deadline.")
    store = AiWorkspace::DialoguePolicyStore.new
    selection = {expected_revision: 0, preset: "clarify_and_handoff_v1", locale: "en",
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC", windows: (1..7).map { |day| [day, 0, 1440] }),
      goal_source: "room_instructions", use_instruction: true}
    reviewed = store.review_product_preset!(actor: @owner, room: @room, **selection)
    store.apply_product_preset!(actor: @owner, room: @room, confirmed: true,
      review_token: reviewed.fetch(:review_token), **selection)
    revision_count = AiDialoguePolicyRevision.count
    find("#{fold} > summary").click
    within(root) do
      assert_selector "[data-automation-mode='suggest']", text: "Suggest"
      assert_text "Clarify and hand off"
      assert_text "Shared room goal"
      assert_text "Peer agreement required"
      assert_no_selector "button[data-dialogue-product-status-target='goal']"
    end
    click_button "Close writing settings"
    assert_no_selector "#ai-room-settings[open]"
    assert_no_selector "#{root} [data-dialogue-product-status-target='facts'] dt", visible: :all
    assert_field "chat-text", with: draft
    assert_equal revision_count, AiDialoguePolicyRevision.count
    assert_equal before, [AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialogueSimulation.count,
      @room.messages.count, Notification.count]
  end
end
