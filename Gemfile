# frozen_string_literal: true

source 'https://rubygems.org'

# Runtime dependencies are in next_station.gemspec.
gemspec

group :development, :test do
  gem 'rspec', '~> 3.13'
  gem 'rubocop', '~> 1.93', require: false
end

# Only for the integration specs. The gem itself never requires Rails, Hanami nor OpenTelemetry.
group :test do
  gem 'activerecord', '~> 8.1', require: false
  gem 'dry-auto_inject', '~> 1.1', require: false # constructor injection, as Hanami's Deps
  gem 'hanami', '~> 3.0', require: false
  gem 'hanami-action', '~> 3.0', require: false
  gem 'hanami-db', '~> 3.0', require: false
  gem 'opentelemetry-sdk', '~> 1.14', require: false
  gem 'railties', '~> 8.1', require: false
  gem 'sequel', '~> 5.100', require: false
  gem 'sqlite3', '~> 2.10', platforms: :ruby, require: false
  # sqlite3 is a C extension; JRuby uses the JDBC adapter (its Rails 8.1 line is a prerelease).
  gem 'activerecord-jdbcsqlite3-adapter', '~> 81.0.pre1', platforms: :jruby, require: false
end
