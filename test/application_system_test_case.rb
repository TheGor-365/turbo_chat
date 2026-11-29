require "test_helper"

require "capybara/selenium/driver"

# Capybara 3.40 clears storage with CDP origin "*", which newer Chrome
# rejects. For precisely this reset error, terminate the test browser:
# the next navigation starts a fresh isolated session. Never swallow other
# WebDriver errors or reuse a session whose storage could not be cleared.
module ChromeWildcardResetCompatibility
  def reset!
    super
  rescue Selenium::WebDriver::Error::InvalidArgumentError => error
    raise unless error.message.include?("* is not a valid URL")
    quit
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
