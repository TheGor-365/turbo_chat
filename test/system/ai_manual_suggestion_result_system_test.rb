require "application_system_test_case"
require "minitest/mock"

class AiManualSuggestionResultSystemTest < ApplicationSystemTestCase
  def login_as_owner(user)
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    assert_field "Email", wait: 10
    fill_in "Email", with: user.email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
  end

  # Prepared status is rendered before the bounded height entrance ends.
  # Wait for real browser animation completion before clicking the relocated
  # action, rather than sleeping or repeating a potentially billable click.
  def await_prepared_review(translation: false)
    prefix = translation ? "translation" : "manual"
    assert_selector "[data-ai-draft-target=#{prefix}PreviewStatus]", text: "Prepared locally", wait: 10
    assert_selector "[data-ai-draft-target=#{prefix}Preview]:not([hidden])", wait: 10 do
      page.evaluate_script(<<~JS)
        (() => {
          const panel = document.querySelector("[data-ai-draft-target=#{prefix}Preview]")
          return panel && panel.getBoundingClientRect().height > 0 &&
            !panel.getAnimations().some(animation => animation.id === "sd-preview-entrance" &&
              (animation.pending || animation.playState === "running"))
        })()
      JS
    end
  end

  def review_then_generate(label, translation: false)
    click_button label
    await_prepared_review(translation: translation)
    assert_button label, disabled: false
    click_button label
  end

  test "identical Grok suggestion is clearly reported as no edit and original draft remains untouched" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    original = "I has received document and will answer tomorow."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      login_as_owner(alice)
      visit room_path(room)
      fill_in "chat-text", with: original
      open_message_settings_from_launcher
      assert_selector "#ai-draft-panel:not([hidden]) .sd-ai-manual-generate"
      page.execute_script(<<~JS)
        window.__grokFakeCalls = 0
        const nativeFetch = window.fetch.bind(window)
        const endpoint = document.querySelector(".msg-form").dataset.aiDraftGenerateUrl
        window.fetch = async (url, options) => {
          if (!String(url).includes(endpoint)) return nativeFetch(url, options)
          window.__grokFakeCalls += 1
          window.__grokFakePayload = JSON.parse(options.body)
          return { ok: true, json: async () => ({
            text: #{original.to_json}, cost_usd: "0.000208"
          }) }
        }
      JS
      assert_no_selector "#ai-draft-panel input[type=checkbox]"
      assert_no_selector "#ai-draft-panel .sd-ai-manual-generate .sd-ai-consent-note"
      assert_selector "#ai-draft-panel .sd-ai-policy-card--cost li", text: /Each paid action is explicit/, visible: :all
      click_button "Improve with AI"
      await_prepared_review
      assert_equal 0, page.evaluate_script("window.__grokFakeCalls")
      assert_equal 0, AiUsageReservation.count
      click_button "Improve with AI"
      assert_selector "#ai-draft-panel [data-ai-draft-target='status']", text: /No changes/
      assert_selector "#ai-draft-panel .sd-ai-provider-details", text: /0\.000208/, visible: :all
      assert_no_selector "#ai-draft-panel [data-ai-draft-target='status']", text: /0\.000208/
      assert_field "Editable working copy", with: original
      assert_field "chat-text", with: original
      assert_button "Apply to message", disabled: true
      assert_equal 1, page.evaluate_script("window.__grokFakeCalls")
      assert_equal original, page.evaluate_script("window.__grokFakePayload.draft.text")
      assert_equal "1", page.evaluate_script("window.__grokFakePayload.draft.consent")
      assert_equal 0, room.messages.count
    end
  end

  test "changed Grok suggestion needs explicit Apply and never automatically sends" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    original = "I has received document and will answer tomorow."
    revised = "I have received the document and will answer tomorrow."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      login_as_owner(alice)
      visit room_path(room)
      fill_in "chat-text", with: original
      open_message_settings_from_launcher
      page.execute_script(<<~JS)
        window.__grokFakeCalls = 0
        const nativeFetch = window.fetch.bind(window)
        const endpoint = document.querySelector(".msg-form").dataset.aiDraftGenerateUrl
        window.fetch = async (url, options) => {
          if (!String(url).includes(endpoint)) return nativeFetch(url, options)
          window.__grokFakeCalls += 1
          return { ok: true, json: async () => ({
            text: #{revised.to_json}, cost_usd: "0.000208"
          }) }
        }
      JS
      assert_no_selector "#ai-draft-panel input[type=checkbox]"
      assert_no_selector "#ai-draft-panel .sd-ai-manual-generate .sd-ai-consent-note"
      assert_selector "#ai-draft-panel .sd-ai-policy-card--cost li", text: /Each paid action is explicit/, visible: :all
      review_then_generate("Improve with AI")
      assert_selector "#ai-draft-panel [data-ai-draft-target='status']", text: /Suggested edit/
      assert_selector "#ai-draft-panel .sd-ai-compare-original", text: original
      geometry = page.evaluate_script(<<~JS)
        (() => {
          const left = document.querySelector("#ai-draft-panel .sd-ai-compare-original").getBoundingClientRect()
          const right = document.querySelector("#ai-draft-panel .sd-ai-editable-column").getBoundingClientRect()
          const input = document.querySelector("#ai-draft-edit").getBoundingClientRect()
          return { leftTop: left.top, rightTop: right.top, leftRight: left.right,
                   rightLeft: right.left, inputLeft: input.left, inputRight: input.right }
        })()
      JS
      assert_in_delta geometry.fetch("leftTop"), geometry.fetch("rightTop"), 2
      assert_operator geometry.fetch("rightLeft"), :>, geometry.fetch("leftRight")
      assert_operator geometry.fetch("inputLeft"), :>=, geometry.fetch("rightLeft")
      assert_operator geometry.fetch("inputRight"), :>, geometry.fetch("inputLeft")
      assert_field "Editable working copy", with: revised
      assert_field "chat-text", with: original
      assert_button "Apply to message", disabled: false
      assert_equal 0, room.messages.count

      click_button "Apply to message"
      assert_selector "#ai-draft-panel[hidden]", visible: :all
      assert_field "chat-text", with: revised
      assert_equal 0, room.messages.count
      assert_selector ".sd-ai-quick-undo:not([hidden])", visible: true
      assert_button "Undo applied AI edit"
      click_button "Undo applied AI edit"
      assert_field "chat-text", with: original
      assert_equal 0, room.messages.count
      assert_equal 1, page.evaluate_script("window.__grokFakeCalls")
    end
  end

  test "two distinct manual styles chain on the working copy without sending" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    original = "Please fix my Rails error as soon as you can."
    first = "Could you please help fix my Rails error?"
    second = "Would you mind helping me resolve this Rails issue?"
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      login_as_owner(alice)
      visit room_path(room)
      fill_in "chat-text", with: original
      open_message_settings_from_launcher
      page.execute_script(<<~JS)
        window.__styleCalls = []
        window.__originalFetch = window.fetch.bind(window)
        window.__manualAiEndpoint = document.querySelector(".msg-form").dataset.aiDraftGenerateUrl
        window.fetch = async (url, options) => {
          if (!String(url).includes(window.__manualAiEndpoint)) {
            return window.__originalFetch(url, options)
          }
          const payload = JSON.parse(options.body)
          window.__styleCalls.push(payload.draft)
          return { ok: true, json: async () => ({
            text: window.__styleCalls.length === 1 ? #{first.to_json} : #{second.to_json},
            cost_usd: "0.000210"
          }) }
        }
      JS
      review_then_generate("Improve with AI")
      assert_field "Editable working copy", with: first
      expand_ai_style(:draft)
      within "#ai-draft-panel .sd-ai-draft-presets" do
        click_button "Friendly"
      end
      assert_button "Rewrite with AI", disabled: false
      review_then_generate("Rewrite with AI")
      assert_field "Editable working copy", with: second
      assert_selector "#ai-draft-panel .sd-ai-compare-original", text: first
      assert_equal ["polish_clarity", "friendly"],
        page.evaluate_script("window.__styleCalls.map(call => call.preset_id)")
      assert_equal first, page.evaluate_script("window.__styleCalls[1].text")
      assert_field "chat-text", with: original
      assert_equal 0, room.messages.count
      click_button "Apply to message"
      assert_field "chat-text", with: second
      assert_equal 0, room.messages.count
    end
  end

  test "local formatted preview has a bounded entrance and preserves the unsent draft" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    original = "Review the quantity validation before estimating the work."
    reservations = AiUsageReservation.count
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      login_as_owner(alice)
      visit room_path(room)
      fill_in "chat-text", with: original
      open_message_settings_from_launcher
      page.execute_script(<<~JS)
        window.__previewEntrances = []
        const nativeAnimate = Element.prototype.animate
        const nativeMatchMedia = window.matchMedia.bind(window)
        window.matchMedia = query => query === "(prefers-reduced-motion: reduce)" ?
          {matches: false} : nativeMatchMedia(query)
        Element.prototype.animate = function(frames, options) {
          if (this.matches("[data-ai-draft-target=preview]")) {
            window.__previewEntrances.push({frames, options})
          }
          return nativeAnimate.call(this, frames, options)
        }
      JS
      click_button "Preview locally"
      assert_selector ".sd-ai-deliverable-preview[open]:not([hidden]) .sd-ai-deliverable-preview__body", text: original
      entry = page.evaluate_script("window.__previewEntrances[0]")
      assert_equal 240, entry.fetch("options").fetch("duration")
      assert_equal "0px", entry.fetch("frames").first.fetch("height")
      assert_equal 1, entry.fetch("frames").last.fetch("opacity")
      assert_field "Editable working copy", with: original
      assert_field "chat-text", with: original
      assert_button "Apply to message", disabled: true
      assert_equal 0, room.messages.count
      assert_equal reservations, AiUsageReservation.count
    end
  end

  test "manual free preview compiles the working copy and late generation cannot overwrite a reopened editor" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    original = "Original composer text."
    working = "Revised working copy only."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      login_as_owner(alice)
      visit room_path(room)
      fill_in "chat-text", with: original
      open_message_settings_from_launcher
      fill_in "Editable working copy", with: working
      page.execute_script(<<~JS)
        window.__manualPreviewCalls = []
        window.__manualGenerationCalls = []
        const nativeFetch = window.fetch.bind(window)
        const form = document.querySelector(".msg-form")
        window.fetch = (url, options) => {
          if (String(url).includes(form.dataset.aiDraftWorkingPreviewUrl)) {
            window.__manualPreviewCalls.push(JSON.parse(options.body).preview)
            return nativeFetch(url, options).then(async response => {
              window.__manualReview = await response.clone().json()
              return response
            })
          }
          if (String(url).includes(form.dataset.aiDraftGenerateUrl)) {
            window.__manualGenerationCalls.push(JSON.parse(options.body).draft)
            return new Promise(resolve => { window.__resolveLateManual = () => resolve({
              ok: true, json: async () => ({text: "Late output must not appear.", cost_usd: "0.000210"})
            }) })
          }
          return nativeFetch(url, options)
        }
      JS
      find(".sd-ai-manual-one-shot > summary").click
      # Auto language deliberately has no explicit language prompt section.
      # Exercise all three explicit overrides before asserting their sections.
      {"preset" => "Concise", "language" => "Russian", "tone" => "Warm"}.each do |key, label|
        find("#sd-manual-#{key} + .sd-ui-select .sd-ui-select__trigger").click
        find("#sd-manual-#{key} + .sd-ui-select .sd-ui-select__option", text: label, exact_text: true).click
      end
      click_button "Preview next manual edit (free)"
      assert_selector "[data-ai-draft-target=manualPreviewStatus]", text: "Prepared locally", wait: 10
      assert_selector ".sd-ai-manual-preview-draft", exact_text: working
      assert_selector ".sd-ai-manual-request-preview [data-prompt-section=task]"
      assert_selector ".sd-ai-manual-request-preview [data-prompt-section=language]"
      assert_selector ".sd-ai-manual-request-preview [data-prompt-section=tone]"
      assert_equal 1, page.evaluate_script("window.__manualPreviewCalls.length")
      assert_equal 0, page.evaluate_script("window.__manualGenerationCalls.length")
      assert_equal 0, AiUsageReservation.count
      click_button "Shorten with AI"
      assert_equal 1, page.evaluate_script("window.__manualGenerationCalls.length")
      preview = page.evaluate_script("window.__manualPreviewCalls[0]")
      paid = page.evaluate_script("window.__manualGenerationCalls[0]")
      assert_equal working, preview.fetch("draft_text")
      assert_equal ["concise", "ru", "warm"], preview.values_at("preset_id", "writing_language", "writing_tone")
      assert_equal preview.fetch("draft_text"), paid.fetch("text")
      signed = page.evaluate_script("window.__manualReview")
      assert_equal signed.fetch("prepared_request_id"), paid.fetch("request_id")
      assert_equal signed.fetch("prepared_review_token"), paid.fetch("prepared_review_token")
      assert_operator paid.fetch("prepared_review_token").length, :>, 20
      assert_equal 1, page.evaluate_script("window.__manualPreviewCalls.length")
      assert_equal preview.slice("preset_id", "writing_language", "writing_tone"), paid.slice("preset_id", "writing_language", "writing_tone")
      click_button "Close draft review"
      open_message_settings_from_launcher
      fill_in "Editable working copy", with: working
      page.execute_script("window.__resolveLateManual()")
      assert_button "Improve with AI", disabled: false, wait: 10
      assert_field "Editable working copy", with: working
      assert_field "chat-text", with: original
      assert_no_selector ".sd-ai-manual-request-preview:not([hidden])"
      assert_equal 0, room.messages.count
      assert_equal 0, AiUsageReservation.count
    end
  end

  test "free translation preview uses only target and discards stale responses" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    original = "Review the quantity validation."
    working = "Review the quantity validation before quoting."
    reservations = AiUsageReservation.count
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      login_as_owner(alice)
      visit room_path(room)
      fill_in "chat-text", with: original
      open_message_settings_from_launcher
      fill_in "Editable working copy", with: working
      assert_button "Preview translation (free)", disabled: true
      find(".sd-ai-manual-one-shot > summary").click
      find("#sd-manual-preset + .sd-ui-select .sd-ui-select__trigger").click
      find("#sd-manual-preset + .sd-ui-select .sd-ui-select__option", text: "Concise", exact_text: true).click
      page.execute_script(<<~JS)
        window.__translationPreviewCalls = []
        window.__translationPaidCalls = 0
        const nativeFetch = window.fetch.bind(window)
        const form = document.querySelector(".msg-form")
        window.fetch = async (url, options) => {
          if (String(url).includes(form.dataset.aiDraftGenerateUrl)) {
            window.__translationPaidCalls++
            throw new Error("No paid calls in free preview")
          }
          if (!String(url).includes(form.dataset.aiDraftWorkingPreviewUrl)) return nativeFetch(url, options)
          window.__translationPreviewCalls.push(JSON.parse(options.body).preview)
          const response = await nativeFetch(url, options)
          if (!window.__holdTranslationPreview) return response
          const data = await response.json()
          return new Promise(resolve => {
            window.__releaseTranslationPreview = () => {
              resolve({ok: response.ok, json: async () => data})
              setTimeout(() => { document.documentElement.dataset.translationReleased = "true" }, 0)
            }
            document.documentElement.dataset.translationHeld = "true"
          })
        }
      JS
      choose_target = ->(label) do
        find("#ai-draft-target-locale + .sd-ui-select .sd-ui-select__trigger").click
        find("#ai-draft-target-locale + .sd-ui-select .sd-ui-select__option", text: label, exact_text: true).click
      end
      choose_target.call("Español")
      click_button "Preview translation (free)"
      assert_selector "[data-ai-draft-target=translationPreviewStatus]", text: "Prepared locally", wait: 10
      assert_selector ".sd-ai-translation-request-preview pre", exact_text: working
      assert_selector ".sd-ai-translation-request-preview [data-prompt-section=task]"
      assert_selector "[data-ai-draft-target=translationPreviewFacts]", text: "Español"
      find(".sd-ai-translation-request-preview [data-prompt-section=language] > summary").click
      assert_selector ".sd-ai-translation-request-preview [data-prompt-section=language][open] .sd-prompt-tree__exact",
        exact_text: "Target language: Spanish."
      assert_no_selector ".sd-ai-translation-request-preview [data-prompt-section=tone]"
      payload = page.evaluate_script("window.__translationPreviewCalls[0]")
      assert_equal({"mode" => "beautify", "working_copy" => true, "draft_text" => working,
        "preset_id" => "translate_preserving_tone", "target_locale" => "es"}, payload)
      assert_equal "concise", page.evaluate_script("document.querySelector('#sd-manual-preset').value")
      assert_field "chat-text", with: original
      assert_field "Editable working copy", with: working

      page.execute_script("window.__holdTranslationPreview = true")
      click_button "Preview translation (free)"
      assert_selector "html[data-translation-held=true]", visible: :all
      choose_target.call("Русский")
      assert_no_selector ".sd-ai-translation-request-preview:not([hidden])"
      page.execute_script("window.__releaseTranslationPreview()")
      assert_selector "html[data-translation-released=true]", visible: :all
      assert_no_selector ".sd-ai-translation-request-preview:not([hidden])"
      page.execute_script("window.__holdTranslationPreview = false")
      click_button "Preview translation (free)"
      assert_selector "[data-ai-draft-target=translationPreviewStatus]", text: "Prepared locally", wait: 10
      assert_selector "[data-ai-draft-target=translationPreviewFacts]", text: "Русский"
      find(".sd-ai-translation-request-preview [data-prompt-section=language] > summary").click
      assert_selector ".sd-ai-translation-request-preview [data-prompt-section=language][open] .sd-prompt-tree__exact",
        exact_text: "Target language: Russian."
      assert_equal "ru", page.evaluate_script("window.__translationPreviewCalls[2].target_locale")
      assert_equal 0, page.evaluate_script("window.__translationPaidCalls")
      assert_field "chat-text", with: original
      assert_field "Editable working copy", with: working
      assert_equal 0, room.messages.count
      assert_equal reservations, AiUsageReservation.count
    end
  end

  test "manual temporary choices are isolated from saved profile and separate translation operation" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    active = AiRoomWritingPreference.create!(user: alice, room: room,
      profile_id: "business", writing_style: "professional_client_reply", language: "en", tone: "professional")
    custom = AiRoomCustomWritingPreference.create!(user: alice, room: room,
      writing_style: "technical_summary", language: "hy", tone: "technical")
    before = [active.attributes, custom.attributes]
    reservations = AiUsageReservation.count
    original = "Eric, please investigate why quantity 2 disappears during parameter filtering. The production cause is unconfirmed. The proposed USD 1,200 budget is not approved."
    translated = "Eric, por favor investiga por qué la cantidad 2 desaparece durante el filtrado de parámetros. La causa en producción no está confirmada. El presupuesto propuesto de 1.200 USD no está aprobado."
    revised = "Эрик, проверь, почему количество 2 теряется при фильтрации параметров. Причина в production не подтверждена. Бюджет 1 200 USD не согласован."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      login_as_owner(alice)
      visit room_path(room)
      fill_in "chat-text", with: original
      open_message_settings_from_launcher
      page.execute_script(<<~JS)
        window.__manualCalls = []
        window.__reviewCalls = []
        const originalFetch = window.fetch.bind(window)
        const form = document.querySelector(".msg-form")
        const endpoint = form.dataset.aiDraftGenerateUrl
        window.fetch = async (url, options) => {
          if (String(url).includes(form.dataset.aiDraftWorkingPreviewUrl)) {
            const response = await originalFetch(url, options)
            const data = await response.clone().json()
            window.__reviewCalls.push({input: JSON.parse(options.body).preview, data})
            return response
          }
          if (!String(url).includes(endpoint)) return originalFetch(url, options)
          window.__manualCalls.push(JSON.parse(options.body).draft)
          return {ok: true, json: async () => ({
            text: window.__manualCalls.length === 1 ? #{translated.to_json} : #{revised.to_json},
            cost_usd: "0.000210"
          })}
        }
      JS
      find(".sd-ai-manual-one-shot > summary").click
      assert_no_selector ".sd-ai-manual-one-shot > .sd-ai-plan-tip"
      assert_no_selector ".sd-ai-manual-one-shot [data-ai-draft-target='manualSaved']", visible: :all
      %w[preset language tone].each do |key|
        assert_equal "", page.evaluate_script("document.querySelector('#sd-manual-#{key}').value")
        inherited = page.evaluate_script("document.querySelector('#sd-manual-#{key}').dataset.inheritedLabel")
        assert inherited.present?
        assert_not_equal "Use saved value", inherited
        assert_selector "#sd-manual-#{key} + .sd-ui-select .sd-ui-select__value", text: inherited, exact_text: true
      end
      assert_selector ".sd-ai-manual-one-shot__actions button .sd-icon", count: 2
      assert_equal true, page.evaluate_script(<<~JS)
        (() => {
          const fields = [...document.querySelectorAll(".sd-ai-manual-one-shot__grid > div")]
          const buttons = [...document.querySelectorAll(".sd-ai-manual-one-shot__actions > button")]
          return fields.length === 3 && fields.every(el =>
            Math.abs(el.getBoundingClientRect().top - fields[0].getBoundingClientRect().top) < 2) &&
            buttons.length === 2 && Math.abs(buttons[0].getBoundingClientRect().top -
              buttons[1].getBoundingClientRect().top) < 2
        })()
      JS
      find("#sd-manual-preset + .sd-ui-select .sd-ui-select__trigger").click
      find("#sd-manual-preset + .sd-ui-select .sd-ui-select__option", text: "Concise", exact_text: true).click
      click_button "Use saved settings", exact: true
      assert_selector ".sd-ai-manual-one-shot[open]"
      assert_equal "", page.evaluate_script("document.querySelector('#sd-manual-preset').value")
      assert_equal before, [active.reload.attributes, custom.reload.attributes]
      {"preset" => "Concise", "language" => "Russian", "tone" => "Warm"}.each do |key, label|
        find("#sd-manual-#{key} + .sd-ui-select .sd-ui-select__trigger").click
        find("#sd-manual-#{key} + .sd-ui-select .sd-ui-select__option", text: label, exact_text: true).click
      end
      assert_equal 0, page.evaluate_script("window.__manualCalls.length")
      assert_equal before, [active.reload.attributes, custom.reload.attributes]
      target = "#ai-draft-target-locale + .sd-ui-select"
      find("#{target} .sd-ui-select__trigger").click
      assert_selector "#{target} .sd-ui-select__menu.is-open:not([inert])"
      find("#{target} .sd-ui-select__option", text: "Español").click
      assert_selector "#{target} .sd-ui-select__menu[inert]", visible: :all
      assert_equal "es", page.evaluate_script("document.querySelector('#ai-draft-target-locale').value")
      assert_equal 0, page.evaluate_script("window.__manualCalls.length")
      click_button "Translate with AI"
      await_prepared_review(translation: true)
      assert_equal 0, page.evaluate_script("window.__manualCalls.length")
      assert_equal 1, page.evaluate_script("window.__reviewCalls.length")
      assert_button "Translate with AI", disabled: false
      click_button "Translate with AI"
      assert_field "Editable working copy", with: translated
      payload = page.evaluate_script("window.__manualCalls[0]")
      translation_review = page.evaluate_script("window.__reviewCalls[0].data")
      assert_equal translation_review.fetch("prepared_request_id"), payload.fetch("request_id")
      assert_equal translation_review.fetch("prepared_review_token"), payload.fetch("prepared_review_token")
      assert_equal ["translate_preserving_tone", "es"], payload.values_at("preset_id", "target_locale")
      refute payload.key?("writing_language")
      refute payload.key?("writing_tone")
      click_button "Shorten with AI"
      await_prepared_review
      assert_equal 1, page.evaluate_script("window.__manualCalls.length")
      assert_equal 2, page.evaluate_script("window.__reviewCalls.length")
      review = page.evaluate_script("window.__reviewCalls[1]")
      assert_equal translated, review.fetch("input").fetch("draft_text")
      assert_button "Shorten with AI", disabled: false
      click_button "Shorten with AI"
      assert_selector "#ai-draft-panel [data-ai-draft-target='status']", text: /Suggested edit/
      assert_equal 2, page.evaluate_script("window.__manualCalls.length")
      assert_field "Editable working copy", with: revised
      payload = page.evaluate_script("window.__manualCalls[1]")
      assert_equal review.fetch("data").fetch("prepared_request_id"), payload.fetch("request_id")
      assert_equal review.fetch("data").fetch("prepared_review_token"), payload.fetch("prepared_review_token")
      refute_equal translation_review.fetch("prepared_request_id"), payload.fetch("request_id")
      assert_equal ["concise", "ru", "warm"], payload.values_at("preset_id", "writing_language", "writing_tone")
      refute payload.key?("target_locale")
      assert_equal "", page.evaluate_script("document.querySelector('#sd-manual-preset').value")
      assert_equal "", page.evaluate_script("document.querySelector('#sd-manual-language').value")
      assert_equal "", page.evaluate_script("document.querySelector('#sd-manual-tone').value")
      assert_equal before, [active.reload.attributes, custom.reload.attributes]
      assert_field "chat-text", with: original
      click_button "Apply to message"
      assert_field "chat-text", with: revised
      click_button "Undo applied AI edit"
      assert_field "chat-text", with: original
      assert_equal before, [active.reload.attributes, custom.reload.attributes]
      assert_equal 0, room.messages.count
      assert_equal reservations, AiUsageReservation.count
      assert_equal 2, page.evaluate_script("window.__manualCalls.length")
    end
  end

  test "translation sends only explicit preset and target then requires Apply and ordinary Send" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    input = "Safe synthetic text for a translation."
    translated = "Тестовый перевод."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      login_as_owner(alice)
      visit room_path(room)
      fill_in "chat-text", with: input
      open_message_settings_from_launcher
      expand_ai_style(:draft)
      find("#ai-draft-panel .sd-ai-draft-presets [data-preset-id='friendly']").click
      assert_selector "#ai-draft-panel [data-preset-id='friendly'][aria-pressed='true']"
      assert_selector "#ai-draft-panel .sd-ai-room-preference-sync", text: "Saved to your account for this room", visible: :all, wait: 10
      preference = AiRoomWritingPreference.find_by!(user: alice, room: room)
      before = preference.attributes
      reservation_count = AiUsageReservation.count
      assert_no_selector "#ai-draft-panel [data-preset-id='translate_preserving_tone']", visible: :all
      assert_selector "#ai-draft-panel .sd-ai-translation-controls:not([hidden])"
      assert_button "Translate with AI", disabled: true
      assert_equal false, page.evaluate_script("document.querySelector('#ai-draft-target-locale').disabled")
      find("#ai-draft-target-locale + .sd-ui-select .sd-ui-select__trigger").click
      find("#ai-draft-target-locale + .sd-ui-select .sd-ui-select__option",
        text: "Русский", visible: true).click
      assert_button "Translate with AI", disabled: false
      assert_selector "#ai-draft-panel [data-preset-id='friendly'][aria-pressed='true']"
      assert_equal before, preference.reload.attributes
      assert_equal reservation_count, AiUsageReservation.count
      page.execute_script(<<~JS)
        window.__h3f3Calls = 0
        const nativeFetch = window.fetch.bind(window)
        const endpoint = document.querySelector(".msg-form").dataset.aiDraftGenerateUrl
        window.fetch = async (url, options) => {
          if (!String(url).includes(endpoint)) return nativeFetch(url, options)
          window.__h3f3Calls += 1
          window.__h3f3Payload = JSON.parse(options.body)
          return { ok: true, json: async () => ({
            text: #{translated.to_json}, cost_usd: "0.000208"
          }) }
        }
      JS
      review_then_generate("Translate with AI", translation: true)
      assert_selector "#ai-draft-panel [data-ai-draft-target='status']", text: /Suggested edit/
      assert_equal "translate_preserving_tone",
        page.evaluate_script("window.__h3f3Payload.draft.preset_id")
      assert_equal "ru", page.evaluate_script("window.__h3f3Payload.draft.target_locale")
      assert_operator page.evaluate_script("window.__h3f3Payload.draft.prepared_review_token.length"), :>, 20
      assert_equal "1", page.evaluate_script("window.__h3f3Payload.draft.consent")
      assert_equal input, page.evaluate_script("window.__h3f3Payload.draft.text")
      assert_equal 1, page.evaluate_script("window.__h3f3Calls")
      assert_selector "#ai-draft-panel [data-preset-id='friendly'][aria-pressed='true']"
      assert_button "Translate with AI", disabled: true
      assert_equal "", page.evaluate_script("document.querySelector('#ai-draft-target-locale').value")
      assert_equal before, preference.reload.attributes
      assert_equal reservation_count, AiUsageReservation.count
      assert_field "chat-text", with: input
      assert_field "Editable working copy", with: translated
      assert_equal 0, room.messages.count
      click_button "Apply to message"
      assert_field "chat-text", with: translated
      assert_equal 0, room.messages.count
      click_button "Undo applied AI edit"
      assert_field "chat-text", with: input
      assert_equal 0, room.messages.count
    end
  end
end
