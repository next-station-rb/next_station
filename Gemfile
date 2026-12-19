# frozen_string_literal: true

source 'https://rubygems.org'

# Runtime dependencies are in next_station.gemspec.
gemspec

group :development, :test do
  gem 'rspec', '~> 3.13'
  gem 'rubocop', '~> 1.93', require: false
end

# Only for the integration specs. The gem itself never requires Rails nor OpenTelemetry.
group :test do
  gem 'activerecord', '~> 8.1', require: false
  gem 'opentelemetry-sdk', '~> 1.14', require: false
  gem 'railties', '~> 8.1', require: false
  gem 'sqlite3', '~> 2.10', require: false
end
