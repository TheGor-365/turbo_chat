require "application_system_test_case"
require "minitest/mock"

class AiQuickBeautifySystemTest < ApplicationSystemTestCase
  def sign_in(user)
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    fill_in "Email", with: user.email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
  end

  def room
    @room ||= Room.create_private_room([users(:one), users(:two)],
      "private_#{[users(:one).id, users(:two).id].sort.join('_')}")
  end

  def mock_beautify(source_text, target_room: room)
    proof = AiWorkspace::DraftProvenance.issue(
      actor: users(:one), room: target_room, source_text: source_text)
    page.execute_script(<<~JS)
      window.__grokCalls = 0
      window.__nativeChatFetch = window.fetch.bind(window)
      window.__aiEndpoint = document.querySelector(".msg-form").dataset.quickBeautifyUrl
      window.__quickReviews = []
      const previewEndpoint = document.querySelector(".msg-form").dataset.aiDraftWorkingPreviewUrl
      window.fetch = (url, options) => {
        if (String(url).includes(previewEndpoint)) {
          return window.__nativeChatFetch(url, options).then(async response => {
            window.__quickReviews.push(await response.clone().json())
            return response
          })
        }
        if (String(url).includes(window.__aiEndpoint)) {
          window.__grokCalls++
          window.__lastGrokRequest = JSON.parse(options.body)
          return Promise.resolve({
            ok: true,
            json: async () => ({
              text: #{source_text.to_json},
              cost_usd: "0.000366",
              generation_details: {version:1, model:"grok-4.3", mode:"own_draft", preset_id:"polish_clarity", writing_language:"auto", writing_tone:"neutral", source_count:0, input_tokens:35, output_tokens:10},
              provenance_token: #{proof.to_json}
            })
          })
        }
        return window.__nativeChatFetch(url, options)
      }
    JS
  end

  def open_plan_from_composer
    assert_no_selector ".sd-next-generation-options", visible: :all
    assert_selector ".composer-controls .sd-g1-workspace-launch", count: 1, visible: true
    find(".sd-g1-workspace-launch", visible: true).click
    find("#sd-mobile-workspace [data-workspace-tab='plan']").click
    assert_selector "#sd-ai-effective-plan:not([hidden])", wait: 10
  end

  def beautify(confirm_own: true)
    click_button "Beautify with AI — one paid request per click ($0.10 local reserve; actual cost may vary)"
    if confirm_own
      assert_button "Generate own draft", disabled: false, wait: 10
      click_button "Generate own draft"
    end
  end

  test "temporary Beautify options affect free plan and request but never saved Custom or active profile" do
    actor = users(:one)
    saved = AiRoomWritingPreference.create!(user: actor, room: room, profile_id: "business",
      writing_style: "professional_client_reply", language: "en", tone: "professional")
    custom = AiRoomCustomWritingPreference.create!(user: actor, room: room,
      writing_style: "technical_summary", language: "hy", tone: "technical")
    before = [saved.attributes, custom.attributes]
    reservations = AiUsageReservation.count
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, false) do
        sign_in(actor)
        visit room_path(room, ui_locale: :en)
        fill_in "chat-text", with: "Review the order before agreeing."
        mock_beautify("Review the order first.")
        open_plan_from_composer
        assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
        find(".sd-ai-plan-one-shot > summary").click
        page.current_window.resize_to(400, 793)
        assert_selector ".sd-ai-plan-one-shot__grid .sd-ui-select__trigger", count: 3
        assert_selector ".sd-ai-plan-one-shot__actions > button > .sd-mobile-action-caption", count: 2, visible: true
        assert_equal true, page.evaluate_script(<<~JS)
          (() => {
            const grid = document.querySelector(".sd-ai-plan-one-shot__grid")
            const rail = document.querySelector(".sd-ai-plan-one-shot__actions")
            const fields = [...grid.querySelectorAll(".sd-ui-select__trigger")].map(b => b.getBoundingClientRect())
            const buttons = [...rail.querySelectorAll(":scope > button")]
            const rects = buttons.map(b => b.getBoundingClientRect())
            return fields.length === 3 && fields.every(r => r.height >= 43.5 && Math.abs(r.top-fields[0].top)<2 && Math.abs(r.width-fields[0].width)<2) &&
              buttons.length === 2 && buttons.every(b => b.getAttribute("aria-label") &&
                b.querySelector(".sd-icon").getBoundingClientRect().height >= 21 &&
                getComputedStyle(b.querySelector(".sd-mobile-action-full")).display === "none") &&
              Math.abs(rects[0].top-rects[1].top)<2 && Math.abs(rects[0].width-rects[1].width)<2 &&
              document.documentElement.scrollWidth <= innerWidth + 1
          })()
        JS
        page.current_window.resize_to(1400, 1000)
        {"preset" => "Concise", "language" => "Russian", "tone" => "Warm"}.each do |key, label|
          find("#sd-next-beautify-#{key} + .sd-ui-select .sd-ui-select__trigger").click
          find("#sd-next-beautify-#{key} + .sd-ui-select .sd-ui-select__option", text: label, exact_text: true).click
        end
        click_button "Apply temporary choices"
        assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
        assert_selector ".sd-ai-plan-card--violet .sd-ai-plan-pair__value", text: "Concise"
        assert_selector ".sd-ai-plan-card--violet .sd-ai-plan-pair__value", text: "Russian"
        assert_selector ".sd-ai-plan-card--violet .sd-ai-plan-pair__value", text: "Warm"
        assert_equal 0, page.evaluate_script("window.__grokCalls")
        assert_equal before, [saved.reload.attributes, custom.reload.attributes]
        find("#sd-ai-effective-plan .sd-ai-effective-plan__close").click
        beautify(confirm_own: false)
        assert_selector "#quick-ai-text", visible: true
        assert_equal 1, page.evaluate_script("window.__grokCalls")
        payload = page.evaluate_script("window.__lastGrokRequest.draft")
        assert_equal ["concise", "ru", "warm"], payload.values_at("preset_id", "writing_language", "writing_tone")
        assert_equal before, [saved.reload.attributes, custom.reload.attributes]
        find(".sd-quick-beautify-close").click
        open_plan_from_composer
        assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
        assert_selector ".sd-ai-plan-card--violet .sd-ai-plan-pair__value", text: "Professional Client Reply"
        assert_selector ".sd-ai-plan-card--violet .sd-ai-plan-pair__value", text: "English"
        assert_selector ".sd-ai-plan-card--violet .sd-ai-plan-pair__value", text: "Professional", exact_text: true
        find("#sd-ai-effective-plan .sd-ai-effective-plan__close").click
        assert_equal before, [saved.reload.attributes, custom.reload.attributes]
        assert_field "chat-text", with: "Review the order before agreeing."
        assert_equal 0, room.messages.count
        assert_equal reservations, AiUsageReservation.count
      end
    end
  end

  test "F2 mobile manual one-shot reset and free preview share a dense rail without sending" do
    actor = users(:one)
    saved = AiRoomWritingPreference.create!(user: actor, room: room, profile_id: "business",
      writing_style: "professional_client_reply", language: "en", tone: "professional")
    before = saved.attributes
    reservations = AiUsageReservation.count
    draft = "Review the order before agreeing."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, false) do
        page.current_window.resize_to(400, 793)
        sign_in(actor)
        visit room_path(room, ui_locale: :en)
        fill_in "chat-text", with: draft
        find(".sd-g1-workspace-launch").click
        find("#sd-mobile-workspace [data-workspace-tab='message']").click
        assert_selector "#ai-draft-panel[open]"
        assert_field "ai-draft-edit", with: draft
        assert_selector "[data-ai-draft-target='manualPreviewButton']:not(:disabled)"
        [320, 360, 390, 400, 430, 600].each do |width|
          page.current_window.resize_to(width, 793)
          rail = page.evaluate_script(<<~JS)
            (() => {
              const root = document.querySelector("#ai-draft-panel")
              const rail = root.querySelector(".sd-ai-manual-one-shot__actions")
              const buttons = [...rail.querySelectorAll(":scope > button")]
              const rects = buttons.map(b => b.getBoundingClientRect())
              const css = getComputedStyle(rail)
              return {
                labels:buttons.map(b => b.getAttribute("aria-label")),
                row:css.display === "flex" && css.flexWrap === "nowrap" &&
                  Math.abs(rects[0].top - rects[1].top) < 2,
                hits:rects.every(r => r.width >= 43.5 && r.height >= 43.5),
                glyphs:buttons.every(b => {
                  const caption = b.querySelector(".sd-mobile-action-caption")
                  return caption?.textContent.trim() && caption.getAttribute("aria-hidden") === "true" &&
                    getComputedStyle(caption).display !== "none" &&
                    getComputedStyle(b.querySelector(".sd-mobile-action-full")).display === "none" &&
                    b.querySelector(".sd-icon").getBoundingClientRect().height > parseFloat(getComputedStyle(caption).fontSize)
                }),
                contained:rail.getBoundingClientRect().right <= root.getBoundingClientRect().right + 1 &&
                  document.documentElement.scrollWidth <= innerWidth + 1,
                scroll:["auto","scroll"].includes(css.overflowX)
              }
            })()
          JS
          assert_equal ["Use saved settings", "Preview next manual edit (free)"], rail.fetch("labels")
          %w[row hits glyphs contained scroll].each do |key|
            assert rail.fetch(key), "#{key} at #{width}: #{rail.inspect}"
          end
        end
        page.current_window.resize_to(400, 793)
        find(".sd-ai-manual-one-shot > summary").click
        assert_selector ".sd-ai-manual-one-shot__grid .sd-ui-select__trigger", count: 3
        geometry = page.evaluate_script(<<~JS)
          (() => {
            const grid = document.querySelector(".sd-ai-manual-one-shot__grid")
            const fields = [...grid.querySelectorAll(".sd-ui-select__trigger")]
            const rail = document.querySelector(".sd-ai-translation-action-rail")
            const buttons = [...rail.querySelectorAll(":scope > button")]
            const rect = e => {
              const r = e.getBoundingClientRect()
              return {x:r.x,y:r.y,w:r.width,h:r.height}
            }
            const fr = fields.map(rect), br = buttons.map(rect)
            return {
              fieldCount:fr.length,
              fieldsAligned:fr.length === 3 && fr.every(r=>Math.abs(r.y-fr[0].y)<2 && Math.abs(r.w-fr[0].w)<2 && r.h>=43.5),
              buttonCount:br.length,
              buttonsAligned:br.length === 2 && br.every(r=>r.h>=43.5 && Math.abs(r.y-br[0].y)<2 && Math.abs(r.w-br[0].w)<2),
              labels:buttons.every(b=>!!b.getAttribute("aria-label") && getComputedStyle(b.querySelector(".sd-mobile-action-caption")).display!=="none"),
              pageContained:document.documentElement.scrollWidth <= innerWidth+1,
              fields:fr, buttons:br,
              gridTracks:getComputedStyle(grid).gridTemplateColumns,
              railTracks:getComputedStyle(rail).gridTemplateColumns,
              railDisplay:getComputedStyle(rail).display,
              buttonStyles:buttons.map(b=>{const c=getComputedStyle(b);return {width:c.width,padding:c.padding,border:c.borderWidth,boxSizing:c.boxSizing,display:c.display}}),
              viewport:[innerWidth,innerHeight,document.documentElement.scrollWidth]
            }
          })()
        JS
        assert_equal 3, geometry.fetch("fieldCount"), geometry.inspect
        assert_equal 2, geometry.fetch("buttonCount"), geometry.inspect
        %w[fieldsAligned buttonsAligned labels pageContained].each do |key|
          assert geometry.fetch(key), "F2.4a #{key}: #{geometry.inspect}"
        end
        find("#sd-manual-preset + .sd-ui-select .sd-ui-select__trigger").click
        find("#sd-manual-preset + .sd-ui-select .sd-ui-select__option", text: "Concise", exact_text: true).click
        find("[data-ai-draft-target='manualPreviewButton']").click
        assert_selector "[data-ai-draft-target='manualPreviewStatus']", text: "Prepared locally", wait: 10
        assert_selector "[data-ai-draft-target='manualPreview']:not([hidden])"
        assert_selector "[data-ai-draft-target='manualPreviewFacts']", text: "concise"
        find("[data-ai-draft-target='manualReset']").click
        assert_equal "", find("#sd-manual-preset", visible: :all).value
        assert_selector "[data-ai-draft-target='manualPreview'][hidden]", visible: :all
        assert_field "ai-draft-edit", with: draft
        assert_field "chat-text", with: draft
        assert_equal before, saved.reload.attributes
        assert_equal reservations, AiUsageReservation.count
        assert_equal 0, room.messages.count
      end
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "public Quick Beautify displays own draft review and sends only its signed identity after confirmation" do
    actor = users(:one)
    public_room = Room.create!(name: "Public QA order diagnostics")
    public_room.joinables.create!(user: actor)
    public_room.joinables.create!(user: users(:two))
    public_room.messages.create!(user: users(:two), body: "Unrelated private-to-fixture history sentinel.")
    original = "Eric, verify quantity 2 and missing, zero and negative quantities before implementation. The proposed USD 1,200 budget remains unapproved."
    improved = "Eric, verify positive and invalid quantities before implementation. The proposed USD 1,200 budget is not approved."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in(actor)
      visit room_path(public_room, ui_locale: :en)
      fill_in "chat-text", with: original
      mock_beautify(improved, target_room: public_room)
      beautify(confirm_own: false)
      assert_selector "[data-quick-beautify-target='contextReview']:not([hidden])", text: /Own draft only/
      assert_button "Generate own draft", disabled: false
      assert_equal 0, page.evaluate_script("window.__grokCalls")
      assert_equal 0, AiUsageReservation.count
      assert_equal 1, public_room.messages.count
      find("[data-quick-own-plan] > summary").click
      assert_selector "[data-quick-own-plan-summary]", text: /grok-4\.3.*0\.100000/
      assert_selector "[data-quick-own-plan-tree] [data-prompt-section=scope]"
      review = page.evaluate_script("window.__quickReviews[0]")
      assert_equal [], review.fetch("sources")
      assert_equal [], review.fetch("source_ids")
      assert_equal original, review.fetch("draft_preview")
      assert_not_includes review.to_json, "Unrelated private-to-fixture history sentinel."
      fill_in "chat-text", with: original + " Reporting date is not approved."
      assert_no_selector "[data-quick-beautify-target='contextReview']:not([hidden])"
      assert_equal 0, page.evaluate_script("window.__grokCalls")
      beautify
      assert_selector "#quick-ai-text", visible: true
      assert_equal 1, page.evaluate_script("window.__grokCalls")
      fresh = page.evaluate_script("window.__quickReviews[1]")
      paid = page.evaluate_script("window.__lastGrokRequest.draft")
      assert_equal fresh.fetch("prepared_review_token"), paid.fetch("prepared_review_token")
      assert_equal fresh.fetch("prepared_request_id"), paid.fetch("request_id")
      refute_equal review.fetch("prepared_request_id"), paid.fetch("request_id")
      refute paid.key?("context_token")
      assert_equal 1, public_room.messages.count
      assert_equal 0, AiUsageReservation.count
    end
  end

  test "contextual Beautify previews for free and requires a separate paid confirmation" do
    [users(:one), users(:two)].each do |author|
      AiRoomContextConsent.find_or_initialize_by(room: room, user: author).grant!
    end
    source = room.messages.create!(user: users(:two),
      body: "Orders quantity validation needs review in staging. The USD 1,200 estimate is not approved.")
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
        sign_in(users(:one))
        visit room_path(room, ui_locale: :en)
        fill_in "chat-text", with: "Orders quantity needs review."
        page.execute_script(<<~JS)
          window.__previewCalls = 0
          window.__paidCalls = 0
          const nativeFetch = window.fetch.bind(window)
          const form = document.querySelector(".msg-form")
          window.fetch = (url, options) => {
            if (String(url) === form.dataset.quickBeautifyContextPreviewUrl) {
              window.__previewCalls++
              return nativeFetch(url, options).then(async response => {
                window.__latestReview = await response.clone().json()
                return response
              })
            }
            if (String(url) === form.dataset.quickBeautifyUrl) {
              window.__paidCalls++
              window.__paidPayload = JSON.parse(options.body)
              return Promise.resolve({ok:true,json:async()=>({
                text:"The orders quantity needs review.", outcome:"changed",
                cost_usd:"0.000050", provenance_token:"synthetic-browser-proof-only",
                source_ids:[#{source.id}],
                generation_details:{mode:"contextual_draft",source_refs:["M#{source.id}"]}
              })})
            }
            return nativeFetch(url, options)
          }
        JS
        beautify(confirm_own: false)
        assert_selector "[data-quick-beautify-target='contextReview']:not([hidden])", text: /Permitted sources: 1/
        assert_equal 1, page.evaluate_script("window.__previewCalls")
        assert_equal 0, page.evaluate_script("window.__paidCalls")
        fill_in "chat-text", with: "Orders quantity needs further review."
        assert_no_selector "[data-quick-beautify-target='contextReview']:not([hidden])"
        assert_equal 0, page.evaluate_script("window.__paidCalls")
        beautify(confirm_own: false)
        assert_button "Generate with context", disabled: false
        click_button "Generate with context"
        assert_selector "#quick-ai-text", visible: true
        assert_equal 2, page.evaluate_script("window.__previewCalls")
        assert_equal 1, page.evaluate_script("window.__paidCalls")
        review = page.evaluate_script("window.__latestReview")
        assert_equal review.fetch("context_token"), page.evaluate_script("window.__paidPayload.draft.context_token")
        assert_equal review.fetch("prepared_review_token"), page.evaluate_script("window.__paidPayload.draft.prepared_review_token")
        assert_equal review.fetch("prepared_request_id"), page.evaluate_script("window.__paidPayload.draft.request_id")
        assert_equal "Orders quantity needs further review.", page.evaluate_script("window.__paidPayload.draft.text")
        assert_field "chat-text", with: "Orders quantity needs further review."
        assert_equal 1, room.messages.count
        assert_equal 0, AiUsageReservation.count
      end
    end
  end

  test "A4 expired contextual Beautify review clears disclosed sources and never dispatches" do
    [users(:one), users(:two)].each do |author|
      AiRoomContextConsent.find_or_initialize_by(room: room, user: author).grant!
    end
    source = room.messages.create!(user: users(:two),
      body: "Orders quantity validation needs review in staging. The USD 1,200 estimate is not approved.")
    original = "Orders quantity needs review. Please confirm the staging scope before approving any estimate."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
        sign_in(users(:one))
        visit room_path(room, ui_locale: :en)
        fill_in "chat-text", with: original
        page.execute_script(<<~JS)
          const form = document.querySelector(".msg-form")
          const nativeFetch = window.fetch.bind(window)
          window.__a4BeautifyReviews = []
          window.__a4BeautifyDispatches = 0
          window.__a4RealNow = Date.now
          window.fetch = async (url, options) => {
            if (String(url) === form.dataset.quickBeautifyUrl) {
              window.__a4BeautifyDispatches++
              return new Response("{}", {status: 409})
            }
            const response = await nativeFetch(url, options)
            if (String(url) === form.dataset.quickBeautifyContextPreviewUrl && options?.method === "POST") {
              const review = await response.clone().json()
              if (response.ok) window.__a4BeautifyReviews.push(review.prepared_request_id)
            }
            return response
          }
        JS
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          beautify(confirm_own: false)
          assert_button "Generate with context", disabled: false, wait: 10
          assert_selector "[data-quick-reviewed-knowledge] [data-source-ref='M#{source.id}']"
          assert_equal 1, page.evaluate_script("window.__a4BeautifyReviews.length")
          # Exercise expiry at the action boundary even if the browser timer
          # has not yet fired (e.g. a suspended/background tab).
          page.execute_script("Date.now = () => window.__a4RealNow() + 241000")
          click_button "Generate with context"
          assert_no_selector "[data-quick-beautify-target='contextReview']:not([hidden])"
          assert_no_selector "[data-quick-reviewed-knowledge] [data-source-ref]", visible: :all
          assert_no_selector "#quick-ai-text", visible: true
          assert_equal 0, page.evaluate_script("window.__a4BeautifyDispatches")
          assert_field "chat-text", with: original
          beautify(confirm_own: false)
          assert_button "Generate with context", disabled: false, wait: 10
          assert_selector "[data-quick-reviewed-knowledge] [data-source-ref='M#{source.id}']"
          assert_equal 2, page.evaluate_script("window.__a4BeautifyReviews.length")
          assert page.evaluate_script("window.__a4BeautifyReviews.every(Boolean) && new Set(window.__a4BeautifyReviews).size === 2")
          assert_equal 0, page.evaluate_script("window.__a4BeautifyDispatches")
          assert_field "chat-text", with: original
          find(".sd-quick-beautify-close").click
          assert_no_selector "[data-quick-beautify-target='contextReview']:not([hidden])"
          assert_equal 0, page.evaluate_script("window.__a4BeautifyDispatches")
        end
      ensure
        page.execute_script("if (window.__a4RealNow) Date.now = window.__a4RealNow")
      end
    end
  end

  test "A4 interrupted contextual Beautify preview reports stale and cannot rearm from a late response" do
    actor, peer = users(:one), users(:two)
    [actor, peer].each do |author|
      AiRoomContextConsent.find_or_initialize_by(room: room, user: author).grant!
    end
    source = room.messages.create!(user: peer,
      body: "Orders quantity validation needs review in staging. The USD 1,200 estimate is not approved.")
    original = "Please confirm the staging validation scope before we discuss the unapproved estimate."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
        sign_in(actor)
        visit room_path(room, ui_locale: :en)
        fill_in "chat-text", with: original
        page.execute_script(<<~JS)
          const form = document.querySelector(".msg-form")
          const nativeFetch = window.fetch.bind(window)
          window.__a4BeautifyPreviewCount = 0
          window.__a4BeautifyPaidCount = 0
          window.fetch = async (url, options) => {
            if (String(url) === form.dataset.quickBeautifyUrl) {
              window.__a4BeautifyPaidCount++
              return new Response("{}", {status: 409})
            }
            const response = await nativeFetch(url, options)
            if (String(url) !== form.dataset.quickBeautifyContextPreviewUrl || options?.method !== "POST") return response
            window.__a4BeautifyPreviewCount++
            if (window.__a4BeautifyPreviewCount !== 1) return response
            const data = await response.clone().json()
            window.__a4BeautifyHeldReview = {ok: response.ok, ids: data.source_ids,
              prepared: Boolean(data.prepared_review_token)}
            return new Promise(resolve => {
              window.__a4ReleaseBeautify = () => resolve(response)
              form.dataset.a4BeautifyHeld = "true"
            })
          }
        JS
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          beautify(confirm_own: false)
          assert_selector ".msg-form[data-a4-beautify-held='true']", wait: 10
          assert_equal({"ok" => true, "ids" => [source.id], "prepared" => true},
            page.evaluate_script("window.__a4BeautifyHeldReview"))
          assert_selector "[data-quick-beautify-target='status']", text: "Checking permitted history"
          AiRoomContextConsent.find_by!(room: room, user: peer).revoke!
          page.execute_script("document.dispatchEvent(new CustomEvent('ai-room-context:updated', {detail: {origin: 'realtime'}}))")
          assert_selector "[data-quick-beautify-target='status']", text: "Preview expired or changed. Review again."
          page.execute_script("window.__a4ReleaseBeautify()")
          assert_selector "[data-quick-beautify-target='generate']:not([disabled])", wait: 10
          assert_selector "[data-quick-beautify-target='status']", text: "Preview expired or changed. Review again."
          assert_no_selector "[data-quick-beautify-target='contextReview']:not([hidden])"
          assert_no_selector "[data-quick-reviewed-knowledge] [data-source-ref]", visible: :all
          assert_selector "[data-quick-beautify-target='contextConfirm'][disabled]", visible: :all
          assert_selector "[data-quick-beautify-target='sendAi'][disabled]", visible: :all
          assert_no_selector "#quick-ai-text", visible: true
          assert_field "chat-text", with: original
          assert_equal 1, page.evaluate_script("window.__a4BeautifyPreviewCount")
          assert_equal 0, page.evaluate_script("window.__a4BeautifyPaidCount")
        end
      end
    end
  end

  test "AI arrow sends edited candidate, stamps provenance, and keeps two arrows separate" do
    original = "I has received document and will answer tomorow."
    improved = "I have received the document and will answer tomorrow."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in(users(:one))
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: original
      mock_beautify(improved)
      beautify
      assert_selector ".sd-quick-beautify-panel:not([hidden])", wait: 10
      assert_equal improved, find("#quick-ai-text").value
      assert_field "chat-text", with: original
      alignment = page.evaluate_script(<<~JS)
        (() => {
          const ai = document.querySelector("#quick-ai-text").getBoundingClientRect()
          const human = document.querySelector("#chat-text").getBoundingClientRect()
          const aiSend = document.querySelector(".sd-quick-beautify-send").getBoundingClientRect()
          const humanSend = document.querySelector(".composer-send").getBoundingClientRect()
          const aiGrip = document.querySelector('[data-resize-editor="ai"]').getBoundingClientRect()
          const humanGrip = document.querySelector('[data-resize-editor="manual"]').getBoundingClientRect()
          return {
            left: Math.abs(ai.left - human.left),
            right: Math.abs(ai.right - human.right),
            sendRight: Math.abs(aiSend.right - humanSend.right),
            sendCenter: Math.abs((aiSend.left + aiSend.right) / 2 - (humanSend.left + humanSend.right) / 2),
            gripCenter: Math.abs((aiGrip.left + aiGrip.right) / 2 - (humanGrip.left + humanGrip.right) / 2),
            height: Math.abs(ai.height - human.height),
            gripAboveAi: aiGrip.top < ai.top,
            gripAboveHuman: humanGrip.top < human.top
          }
        })()
      JS
      %w[left right sendRight sendCenter gripCenter].each do |key|
        assert_operator alignment.fetch(key), :<=, 3, "#{key} should align"
      end
      assert_operator alignment.fetch("height"), :<=, 3
      assert alignment.fetch("gripAboveAi")
      assert alignment.fetch("gripAboveHuman")
      assert_no_selector ".sd-quick-beautify-original"
      assert_no_selector ".sd-quick-beautify-actions"
      assert_selector ".sd-quick-beautify-cost", text: "$0.000366"
      assert_no_selector ".sd-quick-beautify-status:not([hidden])", visible: :all
      assert_equal 1, page.evaluate_script("window.__grokCalls")
      assert_equal "polish_clarity", page.evaluate_script("window.__lastGrokRequest.draft.preset_id")
      review = page.evaluate_script("window.__quickReviews[window.__quickReviews.length - 1]")
      paid = page.evaluate_script("window.__lastGrokRequest.draft")
      assert_equal review.fetch("prepared_review_token"), paid.fetch("prepared_review_token")
      assert_equal review.fetch("prepared_request_id"), paid.fetch("request_id")
      assert_equal 0, room.messages.count
      find("#quick-ai-text").set(improved + " I will send an update.")
      click_button "Send AI version"
      assert_selector ".sd-message-origin-mark[data-message-origin=ai_edited]", wait: 10
      assert_equal 1, room.messages.count
      message = room.messages.order(:id).last
      assert_equal improved + " I will send an update.", message.body
      assert message.ai_assisted?
      assert_equal "ai_edited", message.origin
      mark = find("#message_#{message.id} [data-message-origin=ai_edited][role=img]", match: :one)
      assert_equal I18n.t("ui.chat_messages.origin.ai_edited", locale: :en), mark["aria-label"]
      assert_equal 1, page.evaluate_script("window.__grokCalls")
      assert_field "chat-text", with: ""
    end
  end

  test "manual arrow sends only the human text even with an available AI candidate" do
    original = "I has received document and will answer tomorow."
    improved = "I have received the document and will answer tomorrow."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in(users(:one))
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: original
      mock_beautify(improved)
      beautify
      assert_equal improved, find("#quick-ai-text").value
      assert_selector ".sd-quick-beautify-send:not(:disabled)"
      within("form.message-composer") { find("button.composer-send").click }
      assert_selector ".sd-message", text: original, wait: 10
      assert_equal 1, room.messages.count
      message = room.messages.order(:id).last
      assert_equal original, message.body
      assert_not message.ai_assisted?
      assert_equal "manual", message.origin
      mark = find("#message_#{message.id} [data-message-origin=manual][role=img]", match: :one)
      assert_equal I18n.t("ui.chat_messages.origin.manual", locale: :en), mark["aria-label"]
      assert_no_selector "#message_#{message.id} [data-message-origin]:not([data-message-origin=manual])"
      assert_equal 1, page.evaluate_script("window.__grokCalls")
    end
  end

  test "a missing server attestation leaves AI Send disabled but manual Send available" do
    original = "I have a question about my Rails app."
    improved = "I have a question concerning my Rails application."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in(users(:one))
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: original
      page.execute_script(<<~JS)
        const nativeFetch = window.fetch.bind(window)
        const endpoint = document.querySelector(".msg-form").dataset.quickBeautifyUrl
        window.fetch = async (url, options) => String(url).includes(endpoint) ? ({
          ok: true, json: async () => ({
            text: #{improved.to_json}, cost_usd: "0.000366"
          })
        }) : nativeFetch(url, options)
      JS
      beautify
      assert_equal improved, find("#quick-ai-text").value
      assert_button "Send AI version", disabled: true
      assert_selector ".sd-quick-beautify-status", text: /cannot be verified/
      assert_field "chat-text", with: original
      assert_equal 0, room.messages.count
    end
  end

  test "stale async AI response never overwrites later manual typing" do
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in(users(:one))
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: "Original draft for quick review."
      page.execute_script(<<~JS)
        window.__grokCalls = 0
        const nativeFetch = window.fetch.bind(window)
        const endpoint = document.querySelector(".msg-form").dataset.quickBeautifyUrl
        window.fetch = async (url, options) => {
          if (!String(url).includes(endpoint)) return nativeFetch(url, options)
          window.__grokCalls++
          return await new Promise(resolve => {window.__resolveGrok = resolve})
        }
      JS
      beautify
      assert_selector ".sd-quick-beautify-status", text: /paid Grok request/
      fill_in "chat-text", with: "A newer draft while the AI response is pending."
      page.execute_script(<<~JS)
        window.__resolveGrok({ok:true,json:async()=>({
          text:"Outdated suggested response", cost_usd:"0.000366",
          provenance_token:"signed-but-stale"
        })})
      JS
      assert_selector ".sd-quick-beautify-status", text: /outdated AI output discarded/
      assert_button "Send AI version", disabled: true
      assert_field "chat-text", with: "A newer draft while the AI response is pending."
      assert_equal 1, page.evaluate_script("window.__grokCalls")
      assert_equal 0, room.messages.count
    end
  end

  test "long versions expand independently and include touch-friendly resize controls" do
    original = (["A long human-authored paragraph with punctuation."] * 45).join(" ")
    improved = original.sub("paragraph", "document")
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in(users(:one))
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: original
      mock_beautify(improved)
      beautify
      assert_equal improved, find("#quick-ai-text").value
      dimensions = page.evaluate_script(<<~JS)
        (() => {
          const human = document.querySelector("#chat-text")
          const ai = document.querySelector(".sd-quick-beautify-ai-row textarea")
          return [human.offsetHeight, ai.offsetHeight, window.innerHeight]
        })()
      JS
      assert_operator dimensions[0], :>, 100
      assert_operator dimensions[1], :>, 100
      assert_operator dimensions[0], :<=, dimensions[2] * 0.51
      assert_operator dimensions[1], :<=, dimensions[2] * 0.51
      assert_no_selector ".sd-quick-beautify-size"
      assert_no_selector ".sd-quick-beautify-manual-size"
      ai_grip = find(".sd-quick-beautify-grip[data-resize-editor='ai']")
      human_grip = find(".sd-quick-beautify-grip[data-resize-editor='manual']")
      ai_grip.send_keys(:arrow_up)
      adjusted_ai = field_height(".sd-quick-beautify-ai-row textarea")
      assert_operator adjusted_ai, :>, dimensions[1] + 15
      assert_in_delta dimensions[0], field_height("#chat-text"), 10
      human_grip.send_keys(:arrow_up)
      adjusted_human = field_height("#chat-text")
      assert_operator adjusted_human, :>, dimensions[0] + 15
      assert_in_delta adjusted_ai, field_height(".sd-quick-beautify-ai-row textarea"), 10
      # Pointer movement toward the TOP edge also expands, never collapses.
      before_drag = field_height(".sd-quick-beautify-ai-row textarea")
      page.driver.browser.action.move_to(ai_grip.native).click_and_hold
        .move_by(0, -32).release.perform
      assert_operator field_height(".sd-quick-beautify-ai-row textarea"),
        :>, before_drag + 15
      assert_equal 0, room.messages.count
    end
  end

  test "completed Beautify settings are read-only and do not trigger another paid call" do
    original = "Please check report."
    improved = "Please check the report."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in(users(:one))
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: original
      mock_beautify(improved)
      beautify
      assert_selector "#quick-ai-text", visible: true
      find('[data-quick-beautify-target="settingsToggle"]').click
      assert_selector "#sd-ai-effective-plan:not([hidden]) [data-generation-heading]", text: "Generation details"
      within "#sd-ai-effective-plan" do
        assert_selector ".sd-ai-plan-pair", text: /\AModel\s+grok-4\.3\z/
        assert_selector ".sd-ai-plan-pair", text: /\ASources\s+0\z/
        assert_selector ".sd-ai-plan-pair", text: /\ATone\s+Neutral\z/
        assert_no_selector "select", visible: :all
      end
      assert_no_selector "#quick-generation-settings:not([hidden])"
      assert_selector '[data-quick-beautify-target="settingsToggle"][aria-expanded="true"]'
      find("#sd-ai-effective-plan .sd-ai-effective-plan__close").click
      assert_selector '[data-quick-beautify-target="settingsToggle"][aria-expanded="false"]'
      find('[data-quick-beautify-target="settingsToggle"]').click
      assert_selector "#sd-ai-effective-plan:not([hidden]) [data-generation-heading]", text: "Generation details"
      assert_no_selector '[data-quick-beautify-target="regenerate"]', visible: true
      assert_equal 1, page.evaluate_script("window.__grokCalls")
      assert_field "chat-text", with: original
      assert_equal improved, find("#quick-ai-text").value
      assert_equal 0, room.messages.count
    end
  end

  test "failed Beautify preserves human draft and hides orphan AI resize grip" do
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in(users(:one))
      visit room_path(room, ui_locale: :en)
      original = "Please check my order."
      fill_in "chat-text", with: original
      page.execute_script(<<~JS)
        const nativeFetch = window.fetch.bind(window)
        const endpoint = document.querySelector(".msg-form").dataset.quickBeautifyUrl
        window.fetch = (url, options) => String(url).includes(endpoint)
          ? Promise.resolve({ok:false, status:503})
          : nativeFetch(url, options)
      JS
      beautify
      assert_selector ".sd-quick-beautify-status", text: "AI request failed", wait: 10
      assert_no_selector "#quick-ai-text", visible: true
      assert_no_selector '[data-resize-editor="ai"]', visible: true
      assert_selector '[data-resize-editor="manual"]', visible: true
      assert_field "chat-text", with: original
      assert_equal 0, room.messages.count
      assert_equal 0, AiUsageReservation.count
    end
  end

  test "single composer settings icon shows canonical Beautify choices in Plan before paid request" do
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in(users(:one))
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: "Please review the order."
      assert_no_selector ".sd-next-generation-options", visible: :all
      mock_beautify("Please review the order details.")
      open_plan_from_composer
      assert_selector "#sd-ai-effective-plan:not([hidden])", wait: 10
      assert_selector "#sd-ai-effective-plan .sd-workspace-tabs [data-workspace-tab='plan'][aria-current='page']"
      assert_no_selector "#ai-room-settings[open]"
      assert_selector ".sd-ai-plan-card--violet .sd-ai-plan-pair__value", text: "Polish / Clarity"
      assert_field "chat-text", with: "Please review the order."
      assert_equal 0, page.evaluate_script("window.__grokCalls")
      assert_equal 0, AiUsageReservation.count
      find("#sd-ai-effective-plan [data-workspace-tab='room']").click
      assert_selector "#ai-room-settings[open][data-view='room']"
      assert_no_selector "#ai-room-settings [data-ai-draft-target='preset']", visible: :all
      open_personal_writing_from_room
      find("#ai-draft-panel [data-preset-id='professional_client_reply']").click
      assert_selector "#ai-draft-panel[open] [data-preset-id='professional_client_reply'][aria-pressed='true']"
      within("#ai-draft-panel[open]") do
        click_button I18n.t("ui.chat_compose.close_draft", locale: :en)
      end
      assert_no_selector "#ai-draft-panel[open], #ai-room-settings[open]", visible: :all
      assert_field "chat-text", with: "Please review the order."
      open_plan_from_composer
      assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
      assert_selector ".sd-ai-plan-card--violet .sd-ai-plan-pair__value", text: "Professional Client Reply"
      assert_equal 0, page.evaluate_script("window.__grokCalls")
      assert_equal 0, AiUsageReservation.count
      assert_equal 0, room.messages.count
    end
  end

  test "composer keeps explicit Beautify, one AI settings entry and accessible attachments" do
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in(users(:one))
      visit room_path(room, ui_locale: :en)
      order = page.evaluate_script(<<~JS)
        Array.from(document.querySelector('.composer-controls').children)
          .filter(el => !el.classList.contains('visually-hidden'))
          .slice(0, 7).map(el => el.className)
      JS
      assert_includes order.first, "sd-adaptive-ai-action"
      assert_selector ".sd-adaptive-ai-action .sd-ai-answer-entry", visible: true
      assert_selector ".sd-adaptive-ai-action .sd-quick-beautify-trigger", visible: false
      fill_in "chat-text", with: "Draft needs polishing."
      assert_selector ".sd-adaptive-ai-action .sd-quick-beautify-trigger",
        visible: true, wait: 10
      assert_includes order[1], "sd-g1-workspace-launch"
      assert_no_selector ".composer-controls .sd-ai-draft-toggle", visible: :all
      assert_selector ".composer-controls .sd-g1-workspace-launch", count: 1, visible: true
      assert_selector ".sd-g1-workspace-launch", visible: true
      # Existing authorized attachment input/camera actions still exist.
      assert_selector ".composer-controls .composer-attach", visible: true
      assert_selector ".composer-controls .sd-g1-attachments-launch", visible: :all
      assert_selector ".sd-quick-beautify-identity button", count: 1, visible: :all
      assert_selector '.sd-quick-beautify-identity [data-quick-beautify-target="settingsToggle"]', count: 1, visible: :all
      assert_no_selector '[data-quick-beautify-target="regenerate"]', visible: :all
      assert_equal 0, room.messages.count
    end
  end

  test "Context Studio Beautify knowledge uses exact free review and separate signed dispatch" do
    actor, peer = users(:one), users(:two)
    [actor, peer].each do |author|
      AiRoomContextConsent.find_or_initialize_by(room: room, user: author).grant!
    end
    service = AiWorkspace::KnowledgeAssets.new
    selected = service.create!(room: room, actor: peer,
      text: "Catalogue: validate two checkout cases in staging. Price and deployment date remain unapproved.")
    selected = service.share!(room: room, actor: peer, id: selected.id,
      expected_revision: selected.lock_version, confirmed: true)
    excluded = service.create!(room: room, actor: peer,
      text: "Unselected reference: investigate stock after scope confirmation.")
    excluded = service.share!(room: room, actor: peer, id: excluded.id,
      expected_revision: excluded.lock_version, confirmed: true)
    original = "Please confirm the checkout catalogue validation scope. No delivery commitment."
    improved = "Please confirm the two staging checkout validation cases. No delivery commitment is approved."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
        sign_in(actor)
        visit room_path(room, ui_locale: :en)
        fill_in "chat-text", with: original
        page.execute_script(<<~JS)
          window.__knowledgeReviews = []
          window.__knowledgePaid = []
          const nativeFetch = window.fetch.bind(window)
          const form = document.querySelector(".msg-form")
          const preview = form.dataset.quickBeautifyContextPreviewUrl
          const paid = form.dataset.quickBeautifyUrl
          window.fetch = (url, options) => {
            if (String(url) === preview) {
              return nativeFetch(url, options).then(async response => {
                window.__knowledgeReviews.push(await response.clone().json())
                return response
              })
            }
            if (String(url) === paid) {
              window.__knowledgePaid.push(JSON.parse(options.body).draft)
              return Promise.resolve({ok:true,json:async()=>({
                text:#{improved.to_json}, outcome:"changed", cost_usd:"0.000050",
                provenance_token:"synthetic-browser-proof-only",
                source_ids:[], generation_details:{mode:"contextual_draft",source_refs:[],knowledge_refs:[#{("K" + selected.id.to_s).to_json}]}
              })})
            }
            return nativeFetch(url, options)
          }
        JS
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          find(".sd-g1-workspace-launch", visible: true).click
          find("#sd-mobile-workspace [data-workspace-tab='context']").click
          assert_selector "#sd-ai-context-studio[open]", wait: 10
          within ".sd-ai-knowledge" do
            click_button "Knowledge"
            assert_selector "[data-knowledge-id='#{selected.id}']", wait: 10
            assert_text "Beautify knowledge"
            find("[data-select-knowledge='#{selected.id}']").click
            assert_selector "[data-select-knowledge='#{excluded.id}'][aria-pressed='false']"
            click_button "Apply Beautify knowledge"
            assert_text "Applied to Beautify.", wait: 10
            assert_text "1 chosen, 1 applied."
          end
          assert_equal 0, page.evaluate_script("window.__knowledgePaid.length")
          find(".sd-ai-context-studio__close").click
          open_plan_from_composer
          assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
          within "#sd-ai-effective-plan [data-plan-reviewed-knowledge]" do
            assert_selector "[data-source-ref='K#{selected.id}'][open] .sd-ai-plan-source__exact",
              text: selected.body, exact_text: true
            assert_no_text excluded.body
          end
          find("#sd-ai-effective-plan .sd-ai-effective-plan__close").click
          beautify(confirm_own: false)
          assert_selector "[data-quick-beautify-target='contextReview']:not([hidden])", wait: 10
          within "[data-quick-reviewed-knowledge]" do
            assert_selector "[data-source-ref='K#{selected.id}'][open] .sd-ai-plan-source__exact",
              text: selected.body, exact_text: true
            assert_no_text excluded.body
          end
          assert_button "Generate with context", disabled: false
          assert_equal 0, page.evaluate_script("window.__knowledgePaid.length")
          review = page.evaluate_script("window.__knowledgeReviews.at(-1)")
          assert_equal [], review.fetch("source_ids")
          assert_equal [selected.id], review.fetch("knowledge_ids")
          click_button "Generate with context"
          assert_selector "#quick-ai-text", visible: true
          assert_field "chat-text", with: original
          assert_equal improved, find("#quick-ai-text").value
          assert_equal 1, page.evaluate_script("window.__knowledgePaid.length")
          paid = page.evaluate_script("window.__knowledgePaid[0]")
          assert_equal [selected.id], paid.fetch("knowledge_ids")
          assert_equal review.fetch("context_token"), paid.fetch("context_token")
          assert_equal review.fetch("prepared_review_token"), paid.fetch("prepared_review_token")
          assert_equal review.fetch("prepared_request_id"), paid.fetch("request_id")
          assert_no_selector "[data-quick-reviewed-knowledge] [data-plan-reviewed-knowledge]", visible: :all
          assert_selector "[data-quick-beautify-target='sendAi']:not([disabled])"
          service.revoke!(room: room, actor: peer, id: selected.id, expected_revision: selected.lock_version)
          page.execute_script("document.dispatchEvent(new Event('ai-room-context:updated'))")
          assert_selector "[data-quick-beautify-target='sendAi'][disabled]"
          assert_field "chat-text", with: original
          assert_equal 1, page.evaluate_script("window.__knowledgePaid.length")
        end
      end
    end
  end

  test "Beautify History blocks select exact older own and peer messages and bind signed review" do
    actor, peer = users(:one), users(:two)
    [actor, peer].each do |author|
      AiRoomContextConsent.find_or_initialize_by(room: room, user: author).grant!
    end
    older = room.messages.create!(user: actor, body: "Staging only. No production deployment approved.", created_at: 3.days.ago)
    16.times do |i|
      room.messages.create!(user: peer, body: "Unselected invoice discussion checkpoint #{i}.")
    end
    recent = room.messages.create!(user: peer, body: "Two checkout validation cases; price remains unconfirmed.")
    original = "Please confirm the proposed scope. No delivery commitment."
    improved = "Please confirm the two staging validation cases. No delivery commitment."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
        sign_in(actor)
        visit room_path(room, ui_locale: :en)
        fill_in "chat-text", with: original
        page.execute_script(<<~JS)
          window.__historyReviews = []
          window.__historyPaid = []
          const nativeFetch = window.fetch.bind(window)
          const form = document.querySelector(".msg-form")
          window.fetch = (url, options) => {
            if (String(url) === form.dataset.quickBeautifyContextPreviewUrl) {
              return nativeFetch(url, options).then(async response => {
                window.__historyReviews.push(await response.clone().json())
                return response
              })
            }
            if (String(url) === form.dataset.quickBeautifyUrl) {
              window.__historyPaid.push(JSON.parse(options.body).draft)
              return Promise.resolve({ok:true,json:async()=>({
                text:#{improved.to_json}, outcome:"changed", cost_usd:"0.000050",
                provenance_token:"synthetic-browser-proof-only", source_ids:[#{older.id},#{recent.id}],
                generation_details:{mode:"contextual_draft",source_refs:["M#{older.id}","M#{recent.id}"]}
              })})
            }
            return nativeFetch(url, options)
          }
        JS
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          find(".sd-g1-workspace-launch", visible: true).click
          find("#sd-mobile-workspace [data-workspace-tab='context']").click
          assert_selector "#sd-ai-context-studio[open]", wait: 10
          find("[data-scope='beautify']").click
          click_button "History blocks"
          within ".sd-ai-context-summary" do
            assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Block 1/3", wait: 10
            find(".sd-ai-context-message__solo[data-id='#{older.id}']").click
            click_button "Next block"
            assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Block 2/3", wait: 10
            click_button "Next block"
            assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Block 3/3", wait: 10
            find(".sd-ai-context-message__switch[data-id='#{recent.id}']").click
          end
          click_button "Apply selection"
          assert_selector "[data-ai-context-studio-target='notice']", text: "Applied to Beautify", wait: 10
          assert_equal 0, page.evaluate_script("window.__historyPaid.length")
          find(".sd-ai-context-studio__close").click
          open_plan_from_composer
          assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
          within "#sd-ai-effective-plan [data-plan-reviewed-sources]" do
            assert_selector "[data-source-ref='M#{older.id}'][open] .sd-ai-plan-source__exact", text: older.body, exact_text: true
            assert_selector "[data-source-ref='M#{recent.id}'][open] .sd-ai-plan-source__exact", text: recent.body, exact_text: true
            assert_no_text "Unselected invoice discussion"
            assert_no_selector ".sd-ai-plan-source--target"
          end
          find("#sd-ai-effective-plan .sd-ai-effective-plan__close").click
          beautify(confirm_own: false)
          within "[data-quick-reviewed-knowledge] [data-plan-reviewed-sources]" do
            assert_selector "[data-source-ref='M#{older.id}'][open] .sd-ai-plan-source__exact", text: older.body, exact_text: true
            assert_selector "[data-source-ref='M#{recent.id}'][open] .sd-ai-plan-source__exact", text: recent.body, exact_text: true
            assert_no_text "Unselected invoice discussion"
          end
          assert_equal 0, page.evaluate_script("window.__historyPaid.length")
          review = page.evaluate_script("window.__historyReviews.at(-1)")
          assert_equal [older.id, recent.id], review.fetch("selected_ids")
          click_button "Generate with context"
          assert_selector "#quick-ai-text", visible: true, wait: 10
          assert_field "chat-text", with: original
          assert_equal improved, find("#quick-ai-text").value
          paid = page.evaluate_script("window.__historyPaid[0]")
          assert_equal [older.id, recent.id], paid.fetch("selected_ids")
          assert_equal review.fetch("context_token"), paid.fetch("context_token")
          assert_equal review.fetch("prepared_review_token"), paid.fetch("prepared_review_token")
          assert_equal review.fetch("prepared_request_id"), paid.fetch("request_id")
          assert_no_selector "[data-quick-reviewed-knowledge] [data-plan-reviewed-sources]", visible: :all
          assert_selector "[data-quick-beautify-target='sendAi']:not([disabled])"
          AiRoomContextConsent.find_by!(room: room, user: peer).revoke!
          page.execute_script("document.dispatchEvent(new Event('ai-room-context:updated'))")
          assert_selector "[data-quick-beautify-target='sendAi'][disabled]"
          assert_field "chat-text", with: original
        end
      end
    end
  end

  test "Beautify explicitly selects a room instruction revision and invalidates its signed result" do
    actor, peer = users(:one), users(:two)
    [actor, peer].each do |author|
      AiRoomContextConsent.find_or_initialize_by(room: room, user: author).grant!
    end
    instruction = room.ai_instruction_revisions.create!(editor: actor, revision_number: 1,
      content: "Purpose: clarify staging validation. Do not promise production delivery or quote a fee.")
    original = "Could you confirm the two staging validation cases before any delivery commitment?"
    improved = "Please confirm both staging validation cases before we discuss delivery."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
        sign_in(actor)
        visit room_path(room, ui_locale: :en)
        fill_in "chat-text", with: original
        page.execute_script(<<~JS)
          window.__instructionReviews = []
          window.__instructionPaid = []
          const nativeFetch = window.fetch.bind(window)
          const form = document.querySelector(".msg-form")
          window.fetch = (url, options) => {
            if (String(url) === form.dataset.quickBeautifyContextPreviewUrl) {
              return nativeFetch(url, options).then(async response => {
                window.__instructionReviews.push(await response.clone().json())
                return response
              })
            }
            if (String(url) === form.dataset.quickBeautifyUrl) {
              window.__instructionPaid.push(JSON.parse(options.body).draft)
              return Promise.resolve({ok:true,json:async()=>({
                text:#{improved.to_json}, outcome:"changed", cost_usd:"0.000050",
                provenance_token:"synthetic-browser-proof-only", source_ids:[],
                generation_details:{mode:"contextual_draft",source_refs:[],instruction_revision:1}
              })})
            }
            return nativeFetch(url, options)
          }
        JS
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          open_plan_from_composer
          assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
          assert_no_selector "[data-plan-reviewed-instruction]", visible: :all
          click_button "Include this revision in Beautify"
          assert_selector "[data-plan-reviewed-instruction]", text: instruction.content, wait: 10
          assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally"
          assert_selector ".sd-ai-effective-plan__body", text: "grok-4.3"
          assert_equal 0, page.evaluate_script("window.__instructionPaid.length")
          click_button "Remove instructions from Beautify"
          assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
          assert_no_selector "[data-plan-reviewed-instruction]", visible: :all
          click_button "Include this revision in Beautify"
          assert_selector "[data-plan-reviewed-instruction]", text: instruction.content, wait: 10
          find("#sd-ai-effective-plan .sd-ai-effective-plan__close").click
          assert_no_selector "#sd-ai-effective-plan [data-plan-reviewed-instruction]", visible: :all
          beautify(confirm_own: false)
          assert_selector "[data-quick-reviewed-knowledge] [data-plan-reviewed-instruction]",
            text: instruction.content, wait: 10
          assert_equal 0, page.evaluate_script("window.__instructionPaid.length")
          review = page.evaluate_script("window.__instructionReviews.at(-1)")
          assert_equal 1, review.dig("room_instruction", "revision_number")
          click_button "Generate with context"
          assert_selector "#quick-ai-text", visible: true, wait: 10
          assert_equal improved, find("#quick-ai-text").value
          paid = page.evaluate_script("window.__instructionPaid[0]")
          assert_equal 1, paid.fetch("instruction_revision")
          assert_equal review.fetch("context_token"), paid.fetch("context_token")
          assert_equal review.fetch("prepared_review_token"), paid.fetch("prepared_review_token")
          assert_equal review.fetch("prepared_request_id"), paid.fetch("request_id")
          assert_selector "[data-quick-beautify-target='sendAi']:not([disabled])"
          room.ai_instruction_revisions.create!(editor: peer, revision_number: 2,
            content: "Purpose: clarify quantities only. Staging is not yet approved.")
          page.execute_script("document.dispatchEvent(new Event('ai-room-context:updated'))")
          assert_selector "[data-quick-beautify-target='sendAi'][disabled]"
          assert_no_selector "[data-quick-reviewed-knowledge] [data-plan-reviewed-instruction]", visible: :all
          assert_field "chat-text", with: original
          assert_equal 1, page.evaluate_script("window.__instructionPaid.length")
        end
      end
    end
  end

  test "Context Studio author and complement scopes prepare exact Beautify sources without spend" do
    actor, peer = users(:one), users(:two)
    [actor, peer].each do |author|
      AiRoomContextConsent.find_or_initialize_by(room: room, user: author).grant!
    end
    older = room.messages.create!(user: peer, body: "Checkout: two staging cases only; production and USD 1,200 are not approved.")
    excluded = room.messages.create!(user: actor, body: "Unrelated invoice discussion; no agreed payment.")
    recent = room.messages.create!(user: peer, body: "Confirm both checkout validation cases before discussing delivery.")
    original = "Please confirm both checkout cases before agreeing to delivery."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
        sign_in(actor)
        visit room_path(room, ui_locale: :en)
        fill_in "chat-text", with: original
        mock_beautify("Please confirm both checkout cases before we agree to delivery.")
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          find(".sd-g1-workspace-launch", visible: true).click
          find("#sd-mobile-workspace [data-workspace-tab='context']").click
          find("[data-ai-context-studio-target='conversationToggle']").click
          assert_selector ".sd-ai-context-message__switch[data-id='#{excluded.id}']", wait: 10
          find("[data-scope='beautify']").click
          find(".sd-ai-context-message__switch[data-id='#{excluded.id}']").click
          click_button "Apply selection"
          assert_selector "[data-ai-context-studio-target='notice']", text: "Applied to Beautify", wait: 10
          find(".sd-ai-context-studio__close").click
          open_plan_from_composer
          assert_selector "#sd-ai-effective-plan [data-plan-reviewed-sources]", wait: 10
          within "#sd-ai-effective-plan [data-plan-reviewed-sources]" do
            assert_selector "[data-source-ref='M#{older.id}']"
            assert_selector "[data-source-ref='M#{recent.id}']"
            assert_no_selector "[data-source-ref='M#{excluded.id}']"
          end
          find("#sd-ai-effective-plan .sd-ai-effective-plan__close").click
          find(".sd-g1-workspace-launch", visible: true).click
          find("#sd-mobile-workspace [data-workspace-tab='context']").click
          find("[data-ai-context-studio-target='conversationToggle']").click
          assert_selector ".sd-ai-context-message__switch[data-id='#{recent.id}']", wait: 10
          find(".sd-ai-context-studio__preset[data-preset='author']").click
          click_button "Apply selection"
          assert_selector "[data-ai-context-studio-target='notice']", text: "Applied to Beautify", wait: 10
          find(".sd-ai-context-studio__close").click
          beautify(confirm_own: false)
          within "[data-quick-reviewed-knowledge] [data-plan-reviewed-sources]" do
            assert_selector "[data-source-ref='M#{older.id}'] .sd-ai-plan-source__exact", text: older.body, exact_text: true
            assert_selector "[data-source-ref='M#{recent.id}'] .sd-ai-plan-source__exact", text: recent.body, exact_text: true
            assert_no_selector "[data-source-ref='M#{excluded.id}']"
          end
          assert_equal 0, page.evaluate_script("window.__grokCalls")
          assert_field "chat-text", with: original
        end
      end
    end
  end

  test "Context Studio hands off the saved Beautify instruction revision without spend and rejects stale selection" do
    actor, peer = users(:one), users(:two)
    [actor, peer].each do |author|
      AiRoomContextConsent.find_or_initialize_by(room: room, user: author).grant!
    end
    first = room.ai_instruction_revisions.create!(editor: actor, revision_number: 1,
      content: "Clarify the two checkout validation cases in staging. Do not approve USD 1,200 or production deployment.")
    original = "Please confirm both checkout cases before agreeing to a delivery date."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
        sign_in(actor)
        visit room_path(room, ui_locale: :en)
        fill_in "chat-text", with: original
        mock_beautify("Please confirm both checkout cases before we agree to delivery.")
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          find(".sd-g1-workspace-launch", visible: true).click
          find("#sd-mobile-workspace [data-workspace-tab='context']").click
          assert_selector "#sd-ai-context-studio[open]", wait: 10
          find("[data-scope='beautify']").click
          # The My Sets shortcut hides only its own collapsed library.
          # Every other collapsed disclosure must retain a visible header.
          within "#sd-ai-context-studio" do
            assert_selector ".sd-ai-context-summary [data-ai-context-studio-target='summaryToggle'][aria-expanded='false']", visible: true
            assert_selector ".sd-ai-knowledge [data-ai-knowledge-manager-target='toggle'][aria-expanded='false']", visible: true
            assert_selector ".sd-ai-context-instructions [data-ai-context-studio-target='instructionToggle'][aria-expanded='false']", visible: true
            assert_selector ".sd-ai-context-studio__library[data-open='false']", visible: :hidden
          end
          within ".sd-ai-context-instructions" do
            click_button "Room instructions for Beautify"
            assert_selector "[data-ai-context-studio-target='instructionText']", text: first.content, exact_text: true, wait: 10
            click_button "Include this revision in Beautify"
            assert_text "Selected for Beautify.", wait: 10
            assert_button "Remove instructions from Beautify", disabled: false
          end
          find(".sd-ai-context-studio__close").click
          assert_selector "[data-ai-context-studio-target='instructionText'][hidden]", visible: :all
          assert_equal "", page.evaluate_script("document.querySelector('[data-ai-context-studio-target=instructionText]').textContent")
          open_plan_from_composer
          assert_selector "[data-plan-reviewed-instruction]", text: first.content, wait: 10
          find("#sd-ai-effective-plan .sd-ai-effective-plan__close").click
          find(".sd-g1-workspace-launch", visible: true).click
          find("#sd-mobile-workspace [data-workspace-tab='context']").click
          within ".sd-ai-context-instructions" do
            click_button "Room instructions for Beautify"
            assert_text "Selected for Beautify.", wait: 10
            click_button "Remove instructions from Beautify"
            assert_text "Not selected."
            assert_button "Include this revision in Beautify", disabled: false
          end
          second = room.ai_instruction_revisions.create!(editor: peer, revision_number: 2,
            content: "Confirm quantities only; the staging checklist remains unapproved.")
          page.execute_script("document.dispatchEvent(new Event('ai-room-context:updated'))")
          assert_selector "[data-ai-context-studio-target='instructionSection'][data-open='false']", visible: :all
          within ".sd-ai-context-instructions" do
            click_button "Room instructions for Beautify"
            assert_selector "[data-ai-context-studio-target='instructionText']", text: second.content, exact_text: true, wait: 10
            assert_no_text first.content
            click_button "Include this revision in Beautify"
            assert_text "Selected for Beautify.", wait: 10
          end
          find(".sd-ai-context-studio__close").click
          beautify(confirm_own: false)
          assert_selector "[data-quick-reviewed-knowledge] [data-plan-reviewed-instruction]",
            text: second.content, wait: 10
          within "[data-quick-reviewed-knowledge]" do
            assert_no_text first.content
          end
          assert_button "Generate with context", disabled: false
          assert_equal 0, page.evaluate_script("window.__grokCalls")
          assert_field "chat-text", with: original
        end
      end
    end
  end

  test "Beautify Plan uses automatic permitted context and explicit quick scope without implicit spend" do
    actor, peer = users(:one), users(:two)
    [actor, peer].each do |author|
      AiRoomContextConsent.find_or_initialize_by(room: room, user: author).grant!
    end
    source = room.messages.create!(user: peer,
      body: "Checkout quantity validation in staging requires two cases. Production deployment and USD 1,200 are not approved.")
    original = "Please confirm checkout quantity validation in staging before agreeing to production deployment."
    improved = "Please confirm the checkout quantity validation in staging before we agree to production deployment."
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
        sign_in(actor)
        visit room_path(room, ui_locale: :en)
        fill_in "chat-text", with: original
        mock_beautify(improved)
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          open_plan_from_composer
          assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
          assert_selector "[data-plan-reviewed-sources] [data-source-ref='M#{source.id}'] .sd-ai-plan-source__exact",
            text: source.body, exact_text: true
          assert_selector ".sd-ai-effective-plan__body", text: "Polish with permitted conversation context"
          assert_selector ".sd-prompt-tree [data-prompt-section='scope']"
          assert_equal 0, page.evaluate_script("window.__grokCalls")
          click_button "Use only my draft"
          assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
          assert_selector ".sd-ai-effective-plan__body", text: "Quick edit: only your draft."
          assert_no_selector "[data-plan-reviewed-sources]", visible: :all
          own = page.evaluate_script("window.__quickReviews.at(-1)")
          assert_equal "own_draft_only", own.dig("effective_plan", "context", "policy")
          assert_equal [], own.fetch("source_ids")
          click_button "Use permitted context"
          assert_selector "[data-plan-reviewed-sources] [data-source-ref='M#{source.id}']", wait: 10
          assert_equal 0, page.evaluate_script("window.__grokCalls")
          click_button "Use only my draft"
          assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
          own = page.evaluate_script("window.__quickReviews.at(-1)")
          find("#sd-ai-effective-plan .sd-ai-effective-plan__close").click
          beautify(confirm_own: false)
          assert_selector "#quick-ai-text", visible: true, wait: 10
          paid = page.evaluate_script("window.__lastGrokRequest.draft")
          assert_equal own.fetch("prepared_review_token"), paid.fetch("prepared_review_token")
          assert_equal own.fetch("prepared_request_id"), paid.fetch("request_id")
          %w[context_token selected_ids knowledge_ids instruction_revision].each { |key| refute paid.key?(key) }
          assert_equal 1, page.evaluate_script("window.__grokCalls")
          assert_field "chat-text", with: original
          assert_equal improved, find("#quick-ai-text").value
        end
      end
    end
  end

  private

  def field_height(css)
    page.evaluate_script("document.querySelector(#{css.to_json}).getBoundingClientRect().height")
  end
end
