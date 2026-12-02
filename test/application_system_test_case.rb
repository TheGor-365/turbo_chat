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

  # Message styles are always visible; legacy room chooser still discloses.
  def expand_ai_style(panel)
    if panel == :draft
      assert_selector "#ai-draft-panel .sd-ai-draft-presets > button", count: 5
      assert_no_selector "#ai-draft-panel .sd-ai-style-details", visible: :all
      return
    end
    selector = case panel
    when :room then "#ai-room-settings .sd-ai-room-style-picker"
    else raise ArgumentError, "Unknown AI panel"
    end
    assert_selector selector
    unless has_css?("#{selector}[open]", visible: :all)
      find("#{selector} > summary").click
    end
    assert_selector "#{selector}[open]"
  end
end
