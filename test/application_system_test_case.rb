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

  # Writing style now starts collapsed in both panels. A system test that
  # needs the choices must reveal them as a real user would.
  def expand_ai_style(panel)
    selector = case panel
    when :draft then "#ai-draft-panel .sd-ai-style-details"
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
