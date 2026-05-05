source "https://rubygems.org"
git_source(:github) { |repo| "https://github.com/#{repo}.git" }

ruby "3.2.2"

gem "rails", "~> 7.1.0"
gem "puma", "~> 6.0"
gem "sqlite3", "~> 1.6"          # swap for pg in production
gem "bootsnap", require: false
gem "turbo-rails"
gem "stimulus-rails"
gem "importmap-rails"
gem "sprockets-rails"
gem "jbuilder"

# SSH & Network
gem "net-ssh", "~> 7.2"
gem "net-scp", "~> 4.0"

# Background Jobs
gem "sidekiq", "~> 7.2"
gem "sidekiq-web"
gem "sidekiq-cron", "~> 1.9"    # Optional: scheduled polling jobs

# Encryption for stored credentials
gem "attr_encrypted", "~> 4.0"

# Pagination
gem "kaminari"

# HTTP client for Cisco APIs
gem "faraday", "~> 2.7"
gem "faraday-retry"

# Charting
gem "chartkick"
gem "groupdate"

group :development, :test do
  gem "debug"
  gem "rspec-rails"
  gem "factory_bot_rails"
  gem "faker"
end

group :development do
  gem "web-console"
  gem "rack-mini-profiler"
end
