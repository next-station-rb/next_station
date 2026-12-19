# frozen_string_literal: true

source 'https://rubygems.org'

# Specify your gem's dependencies in next_station.gemspec
gemspec

group :development do
  gem 'rspec'
  gem 'rubocop', require: false
end

# Only for the Rails integration specs, which boot an app in a separate process. The gem itself never requires Rails.
group :test do
  gem 'railties', '>= 7.0', require: false
end
