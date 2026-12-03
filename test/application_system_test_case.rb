require "test_helper"

require "capybara/selenium/driver"

# Capybara 3.40 sends an invalid wildcard origin to newer Chrome.
# Preserve its window/alert/navigation reset, clear storage at the actual
# test origin before navigation, and clear browser-wide cookies separately.
# Do not quit the reused driver: its persistent HTTP client may retain the
# stopped ChromeDriver endpoint on the next test.
module ChromeWildcardResetCompatibility
  def reset!
    return super unless @browser

    switch_to_window(window_handles.first)
    window_handles.slice(1..).each { |win| close_window(win) }
    timer = Capybara::Helpers.timer(expire_in: 10)
    begin
      clear_storage
      execute_cdp("Network.clearBrowserCookies")
      @browser.navigate.to("about:blank")
      wait_for_empty_page(timer)
    rescue *unhandled_alert_errors
      accept_unhandled_reset_alert
      retry
    end
  end
end

Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeWildcardResetCompatibility)

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  driven_by :selenium, using: :headless_chrome, screen_size: [1400, 1000]

  # Capybara named sessions (e.g. :bob) outlive an individual Rails system
  # test. Clear every browser context between scenarios, not only :default.
  setup { Capybara.reset_sessions! }

  # One canonical personal editor. Legacy room picker must not exist.
  def open_message_settings_from_launcher
    unless has_css?("#sd-mobile-workspace[open]", visible: true, wait: 0)
      find(".composer-controls .sd-g1-workspace-launch").click
    end
    assert_selector "#sd-mobile-workspace[open]"
    find("#sd-mobile-workspace [data-workspace-tab='message']").click
    assert_selector "#ai-draft-panel[open]"
  end

  def expand_ai_style(panel)
    raise ArgumentError, "Use Message settings for writing preferences" unless panel == :draft
    assert_selector "#ai-draft-panel .sd-ai-draft-presets > button", count: 5
    assert_no_selector "#ai-draft-panel .sd-ai-style-details", visible: :all
    assert_no_selector "#ai-room-settings [data-ai-draft-target='preset']", visible: :all
  end

  def open_personal_writing_from_room
    find("#ai-room-settings .sd-workspace-tabs [data-workspace-tab='message']").click
    assert_selector "#ai-draft-panel[open]"
    expand_ai_style(:draft)
  end

  def expand_writing_profiles
    find("#ai-draft-panel .sd-writing-profile-options > summary").click unless
      has_css?("#ai-draft-panel .sd-writing-profile-options[open]", visible: :all)
    assert_selector "#ai-draft-panel .sd-writing-profile-options[open]"
  end

end
