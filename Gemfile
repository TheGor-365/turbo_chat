source "https://rubygems.org"
git_source(:github) { |repo| "https://github.com/#{repo}.git" }

ruby "3.4.13"

gem "rails", "~> 8.1.0", ">= 8.1.4.1"
# Security advisory DB 2026-12-21: patched Trix and CSS parser transitive dependencies.
gem "action_text-trix", ">= 2.1.20", "< 3.0", require: false
gem "crass", ">= 1.0.10", "< 2.0", require: false
# GHSA-pf93-24xc-xgxc: keep Action Cable above the vulnerable driver series.
gem "websocket-driver", ">= 0.9.1", "< 1.0", require: false
gem "sprockets-rails"
gem "pg", "~> 1.1"
# Security advisory DB 2026-12-25: fixed 8.0.x; exclude vulnerable 8.1.0–8.1.2.
gem "puma", "~> 8.0.5"
gem "jsbundling-rails"
gem "turbo-rails"
gem "stimulus-rails"
gem "cssbundling-rails"
gem "jbuilder"
gem "redis", "~> 4.0"
gem "tzinfo-data", platforms: %i[ mingw mswin x64_mingw jruby ]
gem "bootsnap", require: false
gem "devise", "~> 5.0", ">= 5.0.4"
gem "image_processing", "~> 2.0", ">= 2.0.3"
# ImageProcessing 2.x needs an explicit backend; load native Vips only for media.
gem "ruby-vips", "~> 2.0", require: false
gem "mini_magick"
gem "pagy", "~> 6.0"
# Keep Minitest 5 during the incremental Rails upgrade; re-evaluate on Rails 8.
gem "minitest", "~> 5.25"

# gem "kredis"
# gem "bcrypt", "~> 3.1.7"
# gem "sassc-rails"

group :development, :test do
  gem "debug", platforms: %i[ mri mingw x64_mingw ]
end

group :development do
  gem "web-console"

  # gem "rack-mini-profiler"
  # gem "spring"
end

group :test do
  gem "capybara"
  # Security advisory DB 2026-12-10: fixed URI/template issues in Addressable.
  gem "addressable", ">= 2.10.0", "< 3.0", require: false
  # RubySec GHSA-fmhr-2h97-2qjq: patched archive handling used by Selenium.
  gem "rubyzip", ">= 3.9.0", "< 4.0", require: false
  gem "selenium-webdriver"
  # Selenium 4.11+ includes official Selenium Manager; obsolete webdrivers blocks security updates.
end

gem "rack", "~> 3.2.0", ">= 3.2.9"
