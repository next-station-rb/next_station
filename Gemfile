# frozen_string_literal: true

source 'https://rubygems.org'

# Specify your gem's dependencies in next_station.gemspec
gemspec

group :development do
  gem 'rspec'
  gem 'rubocop', require: false
end

# Only for the Rails and ActiveRecord integration specs. The gem itself never requires Rails.
group :test do
  gem 'activerecord', '>= 7.0', require: false
  gem 'railties', '>= 7.0', require: false
  gem 'sqlite3', require: false, platforms: :mri
  # Only for the tracing specs. The gem itself never requires OpenTelemetry.
  gem 'opentelemetry-sdk', require: false
end
